# Browser egress proxy

Build from this directory with Go 1.22 or later. The binary uses only
the standard library. Place it on the browser host's PATH.

```sh
go test ./...
CGO_ENABLED=0 go build -o "$HOME/.local/bin/eyg-egress" .
```

Each session starts a fresh process. It prints a loopback HTTP proxy URL on
stdout and exits when its owner closes stdin. Send all Chromium requests to
that proxy, including loopback destinations. Keep Chromium's implicit
loopback bypass disabled with `--proxy-bypass-list=<-loopback>`.

The proxy accepts HTTP on port 80 and CONNECT on port 443. It rejects
private, special-use and mixed DNS answers before dialing. Direct connections
use a checked IP. Redirects return to the browser for a fresh destination
check. TLS runs end to end.

An optional `EYG_BROWSER_PROXY` must be an HTTP proxy origin without
credentials. A trusted upstream resolves names again and must enforce its
own public-only policy. Keep host-level network controls in place as well.
