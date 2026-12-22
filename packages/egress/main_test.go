package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestBlockedDestinations(t *testing.T) {
	p := proxy{
		lookup: func(context.Context, string, string) ([]netip.Addr, error) {
			t.Fatal("unexpected lookup")
			return nil, nil
		},
		dial: func(context.Context, string, string) (net.Conn, error) {
			t.Fatal("unexpected connection")
			return nil, nil
		},
	}
	for _, host := range []string{
		"localhost", "x.LOCALHOST.", "my.local", "metadata.google.internal", "db", "127.1",
		"0x7f.0.0.1", "0177.0.0.1", "2130706433", "1.0x7F", "10.0.0.1", "127.0.0.1",
		"0.1.2.3", "100.100.100.200", "168.63.129.16", "169.254.169.254", "172.16.1.1",
		"192.168.0.1", "192.0.0.1", "192.88.99.1", "192.0.2.1", "198.18.1.1", "198.51.100.1",
		"203.0.113.1", "224.0.0.1", "240.0.0.1", "255.255.255.255", "::", "::1", "fc00::1",
		"fe80::1%eth0", "::ffff:127.0.0.1", "64:ff9b::7f00:1", "2001::1", "2001:db8::1",
		"2002:7f00:1::1", "3fff::1", "ff00::1",
	} {
		if _, ok := p.resolve(context.Background(), host); ok {
			t.Errorf("allowed %q", host)
		}
	}
	for _, host := range []string{"1.1.1.1", "2606:4700:4700::1111"} {
		if _, ok := p.resolve(context.Background(), host); !ok {
			t.Errorf("blocked %q", host)
		}
	}
	for _, target := range []string{
		"/local", "file:///etc/hosts", "https://example.org/", "http://example.org:443/",
		"http://name:pass@example.org/", "http://@example.org/", "http://example.org/\\private",
		"http://[::1]/", "http://169.254.169.254/latest",
	} {
		respond(t, p, "GET", target, 403)
	}
	respond(t, p, "TRACE", "http://1.1.1.1/", 403)
	for _, target := range []string{"localhost:443", "[::1]:443", "1.1.1.1:80", "1.1.1.1", "1.1.1.1:443/test"} {
		respond(t, p, "CONNECT", target, 403)
	}
}

func respond(t *testing.T, p proxy, method, target string, expected int) {
	t.Helper()
	w := httptest.NewRecorder()
	p.ServeHTTP(w, httptest.NewRequest(method, target, nil))
	if w.Code != expected {
		t.Errorf("%s %s returned %d, want %d", method, target, w.Code, expected)
	}
}

func TestGateway(t *testing.T) {
	for _, raw := range []string{"https://host", "http://a:b@host/", "http://host/path", "http://host:0", "http://host:65536", "http://host?x", "http://host#x", "http:///"} {
		if _, err := gateway(raw); err == nil {
			t.Errorf("allowed %q", raw)
		}
	}
	u, err := gateway("http://host/")
	if err != nil || u.Host != "host:80" {
		t.Fatal("no default port")
	}
}

func TestDNSAndPinning(t *testing.T) {
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != "site.example" || r.RequestURI != "/a?q=1" {
			t.Errorf("unexpected request %s %s", r.Host, r.RequestURI)
		}
		w.WriteHeader(204)
	}))
	defer site.Close()
	ips := []netip.Addr{netip.MustParseAddr("1.1.1.1"), netip.MustParseAddr("::1")}
	p := proxy{
		lookup: func(context.Context, string, string) ([]netip.Addr, error) { return ips, nil },
		dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if addr != "1.1.1.1:80" {
				t.Errorf("unexpected destination %s", addr)
			}
			return (&net.Dialer{}).DialContext(ctx, network, site.Listener.Addr().String())
		},
	}
	respond(t, p, "GET", "http://site.example/a?q=1", 403)
	respond(t, p, "CONNECT", "site.example:443", 403)
	ips = ips[:1]
	respond(t, p, "GET", "http://site.example/a?q=1", 204)
	ips = []netip.Addr{netip.MustParseAddr("127.0.0.1")}
	respond(t, p, "GET", "http://site.example/a?q=1", 403)
}

func TestGatewayRequests(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "CONNECT" {
			if r.RequestURI != "1.1.1.1:443" {
				t.Errorf("unexpected CONNECT %q", r.RequestURI)
			}
			conn, rw, err := w.(http.Hijacker).Hijack()
			if err != nil {
				t.Error(err)
				return
			}
			defer conn.Close()
			fmt.Fprint(conn, "HTTP/1.1 200 OK\r\n\r\n")
			io.CopyN(conn, rw, 4)
			return
		}
		body, _ := io.ReadAll(r.Body)
		if r.Method != "POST" || r.RequestURI != "http://1.1.1.1/a?q=1" || r.Host != "1.1.1.1" || string(body) != "abc" || r.Header.Get("Proxy-Authorization") != "" || r.Header.Get("Proxy-Connection") != "" {
			t.Error("incorrect POST or leaked proxy header")
		}
		w.Header().Set("Location", "http://169.254.169.254/latest")
		w.WriteHeader(302)
	}))
	defer upstream.Close()
	gatewayURL, _ := url.Parse(upstream.URL)
	server := httptest.NewServer(proxy{gateway: gatewayURL, dial: (&net.Dialer{}).DialContext})
	defer server.Close()
	p, _ := url.Parse(server.URL)
	client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(p)}, Timeout: 3 * time.Second}
	req, _ := http.NewRequest("POST", "http://1.1.1.1/a?q=1", strings.NewReader("abc"))
	req.Header.Set("Proxy-Authorization", "secret")
	req.Header.Set("Proxy-Connection", "keep-alive")
	response, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != 403 || response.Request.URL.Host != "169.254.169.254" {
		t.Fatal("unsafe redirect")
	}
	conn, err := net.Dial("tcp", p.Host)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(3 * time.Second))
	fmt.Fprint(conn, "CONNECT 1.1.1.1:443 HTTP/1.1\r\nHost: 1.1.1.1:443\r\n\r\nping")
	reader := bufio.NewReader(conn)
	reply, err := http.ReadResponse(reader, &http.Request{Method: "CONNECT"})
	if err != nil || reply.StatusCode != 200 {
		t.Fatalf("CONNECT failed %v", err)
	}
	body := make([]byte, 4)
	if _, err := io.ReadFull(reader, body); err != nil || string(body) != "ping" {
		t.Fatal("tunnel failed")
	}
}
