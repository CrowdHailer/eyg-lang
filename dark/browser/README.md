# Browser in the EYG CLI

Run related `perform Browser(...)` calls inside one `browser.run` callback.
The commands share a temporary Chromium profile.
In a [Cloud box](../../packages/cloud/browser.md), submit the callback
body directly. The box installs the handler. The lower-level
[Chromium package](../chromium/README.md) exposes DevTools directly.

## Try it

Install Chromium with its sandbox, OpenSSL, Go 1.22+ and the CLI build
tools (Gleam and Bun). Run as an ordinary user. On Debian the browser
packages are `chromium` and `chromium-sandbox`. Build from the repository
root so the CLI has the new process effects.

```sh
packages/gleam_cli/bin/compile
export PATH="$PWD/packages/gleam_cli/dist:$PATH"
(cd packages/egress && CGO_ENABLED=0 go build -o ../gleam_cli/dist/eyg-egress .)
export EYG_CHROMIUM="$(command -v chromium)"
eyg script dark/browser/example.eyg https://example.com/
eyg script dark/browser/example.eyg https://www.linkedin.com/company/github/
```

Set `EYG_CHROMIUM` and `EYG_EGRESS` to absolute paths if the executables
are outside PATH. For Google Chrome on macOS the usual binary is
`/Applications/Google Chrome.app/Contents/MacOS/Google Chrome`.
The [example](example.eyg) uses an explicit `Evaluate` expression to
read the title, first heading and definition lists from the rendered page.
A site can show a sign-in page or return different content by region.

## Use the effect

```eyg
let browser = import "./dark/browser/index.eyg"
browser.run((_) -> {
  match perform Browser(Navigate("https://example.com/")) {
    Error(reason) -> { Error(reason) }
    Ok(_) -> { perform Browser(ReadTree(Interactive({}))) }
  }
})
```

Each call returns `Ok(page)` or `Error(reason)`. Use `Click(Ref(item.ref))`
with a reference from `page.refs`. `Evaluate(expression)` returns JSON in
`page.text`. Screenshots and downloads return bytes in `page.file.content`.
See [the executable example](test.eyg) for all 19 commands.

## How it works

1. [index.eyg](index.eyg) creates a private directory and starts the
   [egress proxy](../../packages/egress) on first use.
2. [session.eyg](session.eyg) launches sandboxed Chromium through
   [dark/chromium](../chromium/index.eyg). The CLI writes NUL-delimited
   JSON to child descriptor 3 and reads responses and events on 4.
   No debugging port is exposed.
3. [actions.eyg](actions.eyg) uses DOM and Input commands. Tree references
   carry the frame, document and backend node identities. Navigation
   waits for the main frame's DOMContentLoaded event.
4. [files.eyg](files.eyg) handles transfers locally. OpenSSL decodes
   screenshots. The handler releases both children and deletes the profile
   when the callback returns or aborts. The CLI also owns these resources
   for early exit and interruption.

Only run trusted scripts locally. Spawn and Exec have your user permissions.
The Browser proxy checks the resolved IPs of each destination, including
redirects and subresources. Only public HTTP and HTTPS on default ports
are permitted. An optional `EYG_BROWSER_PROXY` must be a trusted HTTP
proxy origin that independently enforces public destinations.

## Offline tests

With the binaries above on PATH, run from the repository root.

```sh
eyg run dark/chromium/test.eyg
eyg run dark/chromium/example.eyg
eyg run dark/browser/tree_test.eyg
eyg run dark/browser/evaluation_test.eyg
(cd packages/egress && go test -count=1 ./...)
```

The Go integration test uses real Chromium and a local upstream fixture.
It checks redirects, private subresources, binary transfers, session
isolation, lazy startup and cleanup. Set `EYG_CHROMIUM` to enable it.

## Inspect a screenshot with WASI

Build the [image tool](../../packages/wasm_image_tool/) and install the
[WASI runner](../../packages/wasi_runner/). From the repository root run

```sh
tool="$PWD/packages/wasm_image_tool/target/wasm32-wasip1/release/image-tool.wasm"
eyg script dark/browser/inspect_screenshot.eyg "$tool"
```

This opens a blank page offline, takes a PNG screenshot and prints its
dimensions. Only the screenshot is placed in the guest's temporary directory.
The browser profile, network and desktop stay outside the guest.
