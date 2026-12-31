# Browser automation in an EYG Cloud box

Use `Fetch` for an HTTP response. Use `perform Browser(command)` when the
page needs to run JavaScript, respond to input or expose its accessibility
tree. A single Cloud effect lets EYG code branch on each result and lets
the box policy inspect or mock each command. To run the same commands
locally, wrap them in the [CLI Browser handler](../../dark/browser/README.md).

## Submit code to a box

Use the [terminal API](./README.md#terminals) with a bearer token for a
member of the organisation that owns the box. Attach a terminal with
`POST /boxes/:id/terminals`, then send a single block to
`POST /terminals/:id/submissions` using the returned cursor. For example,
with an initial cursor of zero, this checks rendering without internet access.

```json
{
  "cursor": 0,
  "code": "match perform Browser(Screenshot({})) { Ok(page) -> { perform WriteFile({path: \"/view.png\", contents: page.file.content}) } Error(reason) -> { Error(reason) } }"
}
```

A 202 response means the submission was accepted. Poll
`GET /terminals/:id/turns?offset=0` for the first result. A pending turn
has `finished: false`. Expect `value: "Ok({})"` and a new box revision.
Read `view.png` through `GET /roots/:cid/entries/view.png` using that
revision's root. Use `POST /terminals/:id/halt` to abort a pending action.

Each submission starts a browser on its first approved command. Browser
tasks run asynchronously, so the terminal can answer status and halt requests.
The browser survives intervening effects such as `Sleep` and `Fetch`. Tabs
share cookies and site storage within that browser. Finishing, failing or
halting a submission discards its profile. The terminal can retain EYG
bindings, but element references expire with the browser. Save files with
`WriteFile` to use them later.

Direct code, scheduled functions and triggers each get a separate scope.
Overlay shares one browser across all `run` calls within a single agent turn.

## Follow a link by reference

Here is a complete EYG block for a Cloud session. The example page has one
link. On a larger page, select an entry in `tree.refs` by its `role` and
`name` before clicking.

```eyg
let then = (result, next) -> {
  match result {
    Ok(value) -> { next(value) }
    Error(reason) -> { Error(reason) }
  }
}
then(perform Browser(Navigate("https://example.com")), (first) -> {
  then(perform Browser(ReadTree(Interactive({}))), (tree) -> {
    match !list_pop(tree.refs) {
      Error(_) -> { Error("No interactive elements") }
      Ok({head}) -> {
        then(perform Browser(Click(Ref(head.ref))), (_) -> {
          then(perform Browser(WaitFor(Css("h1"))), (next) -> {
            Ok({from: first.title, clicked: head.name, to: next.title})
          })
        })
      }
    }
  })
})
```

## Results and targets

A successful command returns `Ok(page)`. Browser errors return
`Error(reason)` with a string that the program can handle. For example,
after a stale reference error, read the current tree and select a fresh
target. Invalid command shapes are type or effect decoding errors.

Every page has `url`, `title` and an integer `tab`. Other fields are empty
unless the command supplies them.

| Field | Contents |
| --- | --- |
| `text` | Accessibility roles, names and values, changes, or the JSON text of an evaluation result |
| `refs` | List of records with string fields `ref`, `role`, `name` and `description` for elements in the read result |
| `tabs` | List of records with `tab`, `url` and `title` |
| `file` | Record with a string `name` and binary `content` |

Use `Ref(element.ref)` for an element in the current tab's latest tree,
in the main frame. A navigation invalidates previous references.
Use `Css("button.submit")` for a known selector. Choose a selector that
matches one element. Both forms work wherever the table uses `target`.

| Command | Behavior |
| --- | --- |
| `Navigate(url)` | Load an absolute public HTTP or HTTPS URL and wait for DOM content. Chromium can render HTTP error pages. Check for the content you expect. |
| `PageInfo({})` | Read current page metadata. |
| `ReadTree(Full({}))` | Read accessible roles, names, values and text in the main frame. |
| `ReadTree(Interactive({}))` | Return controls, links and other clickable elements. |
| `ReadTree(Changes({}))` | Show removed and added lines since the previous read in this document. Every mode updates the full baseline. Only additions have actionable references in the result. |
| `WaitFor(target)` | Wait for an element with a layout box. |
| `Click(target)` | Click an element. |
| `Fill({target, text})` | Replace a field's contents. |
| `Select({target, value})` | Select an enabled option by value using the keyboard. Intermediate selections can fire change events. |
| `Type(text)`, `Press("Enter")` | Insert text at the cursor or send a key combination. |
| `Scroll({x, y})`, `ClickAt({x, y})` | Scroll by pixel deltas or click at viewport coordinates. |
| `Evaluate("document.title")` | Run a JavaScript expression in the current web page. Return a JSON-serializable result in `page.text`. |
| `Screenshot({})` | Capture a viewport PNG in `page.file`. |
| `NewTab(url)`, `Tabs({})` | Open and select a tab, or list open tabs. |
| `SwitchTab(id)`, `CloseTab(id)` | Select or close a tab by integer ID. Keep at least one open. |
| `Download(target)` | Click and wait for a download. Return its suggested name and bytes in `page.file`. |
| `Upload({target, name, content})` | Set a file input from a simple filename and binary bytes, such as the result of `ReadFile`. |

For example, after navigating in the same block, save a screenshot in the box.

```eyg
match perform Browser(Screenshot({})) {
  Ok(page) -> {
    perform WriteFile({path: "/view.png", contents: page.file.content})
  }
  Error(reason) -> { Error(reason) }
}
```

To send a screenshot to an image-capable Ollama model, return
`page.file.content` as the final value of an Overlay tool call. The Cloud
adapter attaches a returned PNG to the tool result. Saving it to the box
alone sends no image. The Mistral and OpenAI adapters currently ignore images.

## Host setup

For development, follow the [Cloud setup](./CONTRIBUTING.md#local-setup).
Build the public-network proxy with Go 1.22+ and install sandbox-capable Chromium.
No npm packages, model key or external browser service are required.

The [Railway service](../../.railway/railway.ts) builds
[`packages/cloud/Dockerfile`](./Dockerfile) from the repository root.
Debian supplies Chromium, fonts and Xvfb. A Go build stage produces the standalone
[egress proxy](../egress). Set `EYG_EGRESS` to its absolute path in a custom release. The image
runs as a non-root user and copies the EYG sources under `/app/browser`.
Set `EYG_BROWSER_ROOT` to that tree in a custom release. Keep the existing
Postgres, bucket, secret key and API port. No storage migration is needed.

### How a command reaches Chromium

1. The box policy checks each command. [The interface](src/cloud/box/browser.gleam)
   reconstructs the input from typed fields and strips any extra fields.
   Only validated data crosses into a separate, trusted EYG evaluation.
2. A submission owns a BEAM process that loads the checked-in
   [Browser implementation](../../dark/browser/session.eyg) and keeps
   its state across commands. It invokes the same `start_on` and `step`
   functions used by the CLI. The trusted evaluator handles JSON, clocks,
   sleep, file transfers and a restricted set of process operations.
3. The session owner starts the proxy and sandboxed Chromium. Erlang's
   `nouse_stdio` port option connects descriptors 3 and 4 directly to the
   [EYG Chromium client](../../dark/chromium/index.eyg). The allowed
   executable, profile and proxy come from the host. Browser commands
   cannot supply startup flags. No debugging TCP port is exposed.
4. The box receives an EYG result, including any binary file content.
   It never receives a process handle or a DevTools session ID. On halt,
   completion, timeout or owner exit the session releases its ports and
   deletes the temporary profile. A box cannot use `Spawn` or `Exec` to
   start its own process.

### Release check

Build from the repo root. On a Docker host that restricts user namespaces,
use the [Playwright Docker guidance](https://playwright.dev/docs/docker)
and its [seccomp profile](https://raw.githubusercontent.com/microsoft/playwright/ae935a43d9e376e4759548f6b3c6905c7b282333/utils/docker/seccomp_profile.json) for untrusted pages. Keep the Chromium
sandbox enabled. This check needs neither network access nor service secrets.

```sh
docker build -f packages/cloud/Dockerfile -t eyg-cloud .
docker run --rm --init --network none -e EYG_SCREEN_CAPTURE=1 \
  --security-opt "seccomp=$PWD/seccomp_profile.json" \
  --entrypoint sh eyg-cloud -c 'exec erl -noshell -pa /app/*/ebin \
    -eval "{ok, _} = application:ensure_all_started(cloud), cloud@beam@box_session:check(), halt()."'
```

Use the local path of the reviewed profile above. On a host with a
compatible policy already in place, omit the `--security-opt` line.
Run the same check on the target host before rollout, then try the
terminal submission above against a staging box.
`/health` checks the API and does not launch a browser.

### Hosting choices

| Option | When to use it | Operational impact |
| --- | --- | --- |
| In the Cloud replica (implemented) | Low concurrency and a sandbox-compatible host | No remote browser credentials. Each Chromium shares CPU, memory and temporary disk with the API. |
| Dedicated worker on your infrastructure | More isolation or a host that blocks Chromium's sandbox | Run the browser with independent quotas and egress controls. Provide a private authenticated CDP transport, cancellation and file transfer. |
| Managed browser sessions | Bursty load or limited capacity to maintain Chromium | Budget for session minutes, network traffic, concurrency and cold starts. Check region, log and recording retention, session deletion and public-network enforcement. |

A remote browser needs a new adapter. The provider must enforce network
rules at its own egress point, including redirects and subresources.
Keep provider credentials on the host. Map each submission to a fresh
session and close it on halt, timeout and completion. The EYG effect can
stay unchanged. `EYG_BROWSER_PROXY` only configures outbound HTTP traffic.

### Policy and isolation

A terminal loads the host's `policy.eyg` when it starts. A missing or
invalid gate fails closed for Browser. Reattach terminals after a policy
change. The default file includes `browser: pass`. Add that field to
custom policies to allow the commands. When using a named policy in
`/_box/policies`, include its `browser` field as well. A named policy
without that field cannot perform Browser. The named policy runs before
the host gate. To deny browsing without launching
a worker, use `browser: (_) -> { Mock(Error("Browser disabled")) }`.
A gate can also examine the command tag and return a rewritten `Pass`.
An approved action can run page scripts, submit forms and follow redirects.
The gate applies to EYG commands. Network requests that a page initiates
are subject to the proxy rules below. Treat page content and downloaded
data as untrusted.

The browser uses a private profile, a minimal environment and a
per-session HTTP proxy bound to loopback. The proxy allows web traffic on
default ports, checks resolved addresses on each connection and connects
to a checked IP. It rejects private and loopback destinations, including
redirects and subresources. For managed egress, set `EYG_BROWSER_PROXY`
to a trusted HTTP proxy origin without credentials. The local checks still
apply. The upstream proxy resolves names again and must independently
deny private addresses. Chromium must trust its TLS certificates.

Run the worker with host-level egress and resource limits. The browser
effect exposes neither raw DevTools access nor host paths. It exchanges
file contents with EYG so normal box filesystem policies still apply.
The browser gate does not restrict other effects such as `Fetch` or `Env`.
Treat box code as trusted with its organisation's secrets. The worker
receives no database or bucket credentials from the host environment.
Durable terminal checkpoints record browser activity without storing the
command or response payload. Submitted source, final values and any files
explicitly saved by the program can still contain sensitive information.
There is no live-view endpoint.

### Limits

- `EYG_BROWSER_LIMIT` caps concurrent browser sessions per Cloud replica.
  The default is 2. Values from 0 to 128 are supported, with zero or an
  invalid value disabling launches. At capacity the effect returns
  `Error("Browser capacity reached")`. Retry in a fresh submission.
- Each run can issue 200 Browser commands and 200 Screen commands and manage up to eight tabs at once.
  The worker exits after two minutes without a command.
- CDP commands wait up to 12 seconds. A 25-second action deadline closes an
  unresponsive browser. A failed action returns a reason to the program.
- Tree snapshots keep up to 64 KiB of complete lines and mark truncation.
  Evaluation results above 64 KiB return an error. The transport caps CDP frames
  at 6 MiB. Target metadata, including URL and title, is limited to 64 KiB.
- Requests are limited to 2 MiB as BEAM terms, including binary uploads.
  Returned files and screenshots are limited to 4 MiB. Chromium may use
  more temporary disk space while a download completes.

## Which screen can a program see?

By default, Chromium is headless and all display permissions are off.
`Browser(Screenshot({}))` captures the page viewport under the Browser
policy. `Screen(Capture({}))` captures the entire virtual display, including
browser controls and any visible WASI windows. It returns a 1280 × 720
PNG in `frame.content`.

### Enable Screen on a Cloud replica

The release includes [eyg-screen](../screen) and Xvfb. For a custom build,
install both, put Xvfb on PATH and set `EYG_SCREEN` to the helper path.
Choose the grants on the Cloud host, then restart the replica.

| Host setting | Box policy field | Allowed commands |
| --- | --- | --- |
| `EYG_SCREEN_CAPTURE=1` | `screen_capture` | `Capture({})` |
| `EYG_SCREEN_INPUT=1` | `screen_input` | `Move({x, y})`, `Click({x, y})`, `Type(text)`, `Press(key)` |
| `EYG_WINDOW=1` | `window` | `SpawnWindow({module, arguments, directory})` for an approved WASI guest |

The shipped policy passes these through to the host checks. With a named
policy, include only the gates needed. A missing gate denies that permission.
For example, to allow observation and deny Screen input, grant only
`EYG_SCREEN_CAPTURE=1` and set `screen_capture: pass` in the policy.
A Screen rewrite cannot cross from one permission to the other.
**Also restrict Browser when a program must be
read-only**. Browser has its own screenshot, form input and script commands.

With any display grant enabled, the first approved Browser, Screen or
SpawnWindow request starts a private Xvfb server for that box submission.
Only Browser starts Chromium and its proxy. Screen and WASI windows can
use the display independently of Chromium. `EYG_DISPLAY_LIMIT` limits
simultaneous displays per replica (default 2, 0 disables displays).
Cloud ignores the host display. Xvfb listens only locally and uses
fresh Xauthority credentials. Concurrent boxes never share a display.
On one replica a second terminal cannot acquire the same box display while
the first is using it. Direct and scheduled runs have private sessions.
The session releases the display, browser and guests on completion, halt
or timeout.
No display or login persists between submissions.

For example, submit the following after enabling capture. The file is
written only if the box policy allows it.

```eyg
match perform Screen(Capture({})) {
  Ok(frame) -> {
    perform WriteFile({path: "/screen.png", contents: frame.content})
  }
  Error(reason) -> { Error(reason) }
}
```

Coordinates are display pixels from the top left. Screen uses native X11
events across **all applications** on the display. Clicking selects a window
and keyboard input goes to the focused window. `Type` accepts 1–1024 printable
ASCII characters. `Press` accepts a single key without modifiers. The
[CLI reference](../../guides/cli_effects_reference.md#screen) has examples.
Input returns an acknowledgement with zero dimensions and no pixels.

Screen input is more powerful than page input. Review this permission
before upgrading an existing replica. It can interact with browser controls,
including the address bar. The release installs a [managed Chromium
policy](chromium-policy.json) disabling local file selection and local URLs.
Install equivalent restrictions on custom hosts. Keep desktop input off
unless all applications on the display are trusted with one another.
Xvfb isolates displays. Keep the Chromium sandbox and host egress
restrictions in place to protect files and the network. Cloud has no
native shell.

### Running a WASI window

The image includes the [WASI runner](../wasi_runner/README.md). Enable
only `EYG_WINDOW=1` to let an approved guest draw and receive events
inside its own window. The guest receives no X11 credentials and cannot
capture or inject input into other windows. Its window can overlap them,
so only combine applications you trust to share a display.

The `spawn_wasm` and `wasi_exec` gates must approve the same module,
arguments and directory. Grant the [process operations](../../guides/wasi_exec.md#interactive-commands)
the program uses. See [guest windows](../../guides/wasi_exec.md#guest-windows)
for the API and the [local tests](./CONTRIBUTING.md#browser-and-tests)
for a terminal running a panel alongside Chromium.

### Passing pixels to WASI

To give an image processor those pixels, pass the bytes to
[`WasiExec`](../../guides/wasi_exec.md) as stdin or write them into a dedicated
directory and mount only that directory. See the
[working CLI example](../../dark/browser/inspect_screenshot.eyg).

WASI Preview 1 runs commands. It has no browser, DOM, compositor or desktop
capture API. The [WASI proposals](https://github.com/WebAssembly/WASI/blob/main/docs/Proposals.md)
include HTTP and [WebGPU](https://github.com/WebAssembly/wasi-webgpu).
GPU rendering does not confer permission to inspect an existing screen.
Compiling a rendering library to WebAssembly can be useful for offline
content. It does not provide a Chromium session with JavaScript, navigation
and accessibility. Keep those behind the Browser policy and egress proxy.
