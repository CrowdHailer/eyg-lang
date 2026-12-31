# Chromium

Use the [Chrome DevTools Protocol](https://chromedevtools.github.io/devtools-protocol/)
from EYG over Chromium's private debugging pipe. This library gives the
caller full browser control. Only use it with trusted programs.

Build the current CLI with `packages/gleam_cli/bin/compile`. Set
`EYG_CHROMIUM` to the executable path and run
`packages/gleam_cli/dist/eyg run dark/chromium/example.eyg` to print
the version. The [example](example.eyg) uses a temporary profile with
outbound HTTP disabled. For public web browsing use the higher-level
Browser handler and its egress proxy.

## API

- `chromium.launch(options)` takes the fields of `Spawn` except `pipes`.
  It adds `--remote-debugging-pipe` and descriptors 3 and 4. Choose the
  binary, arguments, profile and environment in the caller.
- `chromium.connect(process, timeout_ms, max_bytes)` wraps an open process.
  `browser.command(method, params)` sends a CDP method and JSON object
  string. `browser.session(id).command(method, params)` addresses an
  attached target using its flattened session ID.
- `chromium.decode(raw, decoder)` decodes the response's `result` with an
  EYG JSON decoder. Protocol errors return `Error(reason)`.
- `session.exchange(method, params)` also returns the intervening events,
  newest first. `session.read(deadline_ms)` waits for the next frame until
  an absolute deadline in the units of `Now`. A timed-out command closes
  the transport to avoid matching a late reply to a new request.
- For concurrent requests, use `chromium.send(process, json)` and
  `chromium.receive(process, timeout_ms, max_bytes)` directly. Assign
  unique IDs and route replies and events yourself. The convenience
  functions assume one outstanding command and reserve ID 1.
- `browser.stop({})` releases the process. The CLI also cleans up any
  remaining handles at the end of the run.

The only transport is the inherited pipe. No debugging port is opened.
Run `eyg run dark/chromium/test.eyg` for an offline protocol test.
