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

## Offline integration

With the current `eyg` and `eyg-egress` on PATH, run the CLI against a
local HTTP fixture with a real sandboxed browser.

```sh
EYG_CHROMIUM="$(command -v chromium)" go test -count=1 -v ./integration
```

To exercise the same page from a local Cloud instance, run
`go run ./integration` and set `EYG_BROWSER_PROXY` to the printed URL before
starting Cloud. With that test gateway configured, `http://1.1.1.1/` serves
a local order form. The fixture attempts a direct loopback image and an
image redirected to loopback, then reports any leak on stderr.

The Cloud suite can use a fresh, automatically scoped fixture. With local
Cloud test services and `EYG_CHROMIUM` configured, build the fixture with
`go build -o "$HOME/.local/bin/eyg-fixture" ./integration` and run
`eyg-fixture gleam test` in `packages/cloud`. The wrapper sets
`EYG_BROWSER_PROXY` and `EYG_BROWSER_FIXTURE=1` for that command and checks
that it attempted the redirect without reaching the private endpoint.

Chrome 159 can stop at an HTTPS-first prompt on the offline HTTP page.
The Go integration tests and `eyg-fixture <command>` use a temporary
launcher that treats only `http://1.1.1.1` as a secure origin while the
test gateway serves that address. The Cloud image excludes the fixture.
For interactive local testing use `eyg-fixture gleam run` to get the same
setup. The normal browser keeps Chrome's HTTPS policy.
