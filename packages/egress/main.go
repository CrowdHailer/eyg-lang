// eyg-egress is a loopback-only HTTP forward proxy. Every request, including
// redirects and subresources, needs a public destination on its default port.
package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const timeout = 30 * time.Second

var (
	dnsName   = regexp.MustCompile("^[a-z0-9_-]+(\\.[a-z0-9_-]+)+$")
	badSuffix = regexp.MustCompile("\\.(local|internal|localhost|[0-9]+|0x[0-9a-f]*)$")
	globalV6  = netip.MustParsePrefix("2000::/3")
	// IsGlobalUnicast includes special-use, documentation and transition networks.
	excluded = []netip.Prefix{
		netip.MustParsePrefix("0.0.0.0/8"),
		netip.MustParsePrefix("100.64.0.0/10"),
		netip.MustParsePrefix("168.63.129.16/32"), // Azure platform endpoint
		netip.MustParsePrefix("192.0.0.0/24"),
		netip.MustParsePrefix("192.0.2.0/24"),
		netip.MustParsePrefix("192.88.99.0/24"),
		netip.MustParsePrefix("198.18.0.0/15"),
		netip.MustParsePrefix("198.51.100.0/24"),
		netip.MustParsePrefix("203.0.113.0/24"),
		netip.MustParsePrefix("240.0.0.0/4"),
		netip.MustParsePrefix("2001::/23"),
		netip.MustParsePrefix("2001:db8::/32"),
		netip.MustParsePrefix("2002::/16"),
		netip.MustParsePrefix("3fff::/20"),
	}
)

func public(ip netip.Addr) bool {
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Zone() != "" || ip.Is6() && !globalV6.Contains(ip) {
		return false
	}
	for _, block := range excluded {
		if block.Contains(ip) {
			return false
		}
	}
	return true
}

type proxy struct {
	gateway *url.URL
	lookup  func(context.Context, string, string) ([]netip.Addr, error)
	dial    func(context.Context, string, string) (net.Conn, error)
}

// Reject ambiguous numeric names and an entire DNS answer if any IP is private.
// Direct connections use a checked IP, never a second lookup of the same name.
func (p proxy) resolve(ctx context.Context, host string) (netip.Addr, bool) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if ip, err := netip.ParseAddr(host); err == nil {
		return ip, public(ip)
	}
	if !dnsName.MatchString(host) || badSuffix.MatchString(host) {
		return netip.Addr{}, false
	}
	ips, err := p.lookup(ctx, "ip", host)
	if err != nil || len(ips) == 0 {
		return netip.Addr{}, false
	}
	for _, ip := range ips {
		if !public(ip.Unmap()) {
			return netip.Addr{}, false
		}
	}
	return ips[0].Unmap(), true
}

func (p proxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	u := r.URL
	host := u.Hostname()
	allowed := false
	switch r.Method {
	case "HEAD", "GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS":
		allowed = u.Scheme == "http" && (u.Port() == "" || u.Port() == "80")
	case "CONNECT":
		allowed = u.Port() == "443" && r.RequestURI == u.Host
	}
	if !allowed || u.User != nil || strings.ContainsAny(r.RequestURI, "\\#") ||
		strings.Contains(u.Host, "%") || len(r.TransferEncoding) > 0 || r.Header.Get("Upgrade") != "" {
		http.Error(w, "Forbidden", http.StatusForbidden)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), timeout)
	defer cancel()
	ip, ok := p.resolve(ctx, host)
	if !ok {
		http.Error(w, "Forbidden", http.StatusForbidden)
		return
	}
	if r.Method == "CONNECT" {
		p.tunnel(ctx, w, host, ip)
		return
	}
	// Rebuild exactly one HTTP request. Strip hop-by-hop headers, including
	// Proxy-Authorization, and never let the caller override the checked Host.
	transport := &http.Transport{
		DialContext: p.dial, ResponseHeaderTimeout: timeout,
		DisableKeepAlives: true, DisableCompression: true,
	}
	if p.gateway != nil {
		transport.Proxy = http.ProxyURL(p.gateway)
	} else {
		transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			return p.dial(ctx, "tcp", net.JoinHostPort(ip.String(), "80"))
		}
	}
	forward := httputil.ReverseProxy{
		Rewrite:   func(pr *httputil.ProxyRequest) { pr.Out.Host = u.Host },
		Transport: transport,
		ErrorLog:  log.New(io.Discard, "", 0),
	}
	forward.ServeHTTP(w, r)
}

func (p proxy) tunnel(ctx context.Context, w http.ResponseWriter, host string, ip netip.Addr) {
	address := net.JoinHostPort(ip.String(), "443")
	if p.gateway != nil {
		address = p.gateway.Host
	}
	upstream, err := p.dial(ctx, "tcp", address)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	defer upstream.Close()
	reader := bufio.NewReader(upstream)
	if p.gateway != nil {
		upstream.SetDeadline(time.Now().Add(timeout))
		target := net.JoinHostPort(host, "443")
		fmt.Fprintf(upstream, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", target, target)
		response, err := http.ReadResponse(reader, &http.Request{Method: "CONNECT"})
		if err != nil || response.StatusCode != http.StatusOK {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		upstream.SetDeadline(time.Time{})
	}
	client, buffered, err := w.(http.Hijacker).Hijack()
	if err != nil {
		return
	}
	defer client.Close()
	io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n")
	go func() {
		io.Copy(upstream, tunnelReader{buffered, client, upstream})
		upstream.Close()
	}()
	io.Copy(client, tunnelReader{reader, client, upstream})
}

// Activity in either direction keeps both ends of the tunnel alive.
type tunnelReader struct {
	input            io.Reader
	client, upstream net.Conn
}

func (r tunnelReader) Read(buf []byte) (int, error) {
	deadline := time.Now().Add(timeout)
	r.client.SetDeadline(deadline)
	r.upstream.SetDeadline(deadline)
	return r.input.Read(buf)
}

func gateway(raw string) (*url.URL, error) {
	if raw == "" {
		return nil, nil
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "http" || u.Hostname() == "" || u.User != nil ||
		(u.Path != "" && u.Path != "/") || strings.ContainsAny(raw, "?#") || strings.HasSuffix(u.Host, ":") {
		return nil, fmt.Errorf("invalid EYG_BROWSER_PROXY")
	}
	if u.Port() == "" {
		u.Host = net.JoinHostPort(u.Hostname(), "80")
	}
	if port, err := strconv.ParseUint(u.Port(), 10, 16); err != nil || port == 0 {
		return nil, fmt.Errorf("invalid EYG_BROWSER_PROXY port")
	}
	return u, nil
}

func main() {
	upstream, err := gateway(os.Getenv("EYG_BROWSER_PROXY"))
	if err != nil {
		log.Fatal(err)
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	server := http.Server{
		Handler:           proxy{upstream, net.DefaultResolver.LookupNetIP, (&net.Dialer{Timeout: timeout}).DialContext},
		ReadHeaderTimeout: timeout, IdleTimeout: timeout,
		ErrorLog: log.New(io.Discard, "", 0),
	}
	go func() { io.Copy(io.Discard, os.Stdin); listener.Close() }()
	fmt.Printf("http://%s\n", listener.Addr())
	server.Serve(listener)
}
