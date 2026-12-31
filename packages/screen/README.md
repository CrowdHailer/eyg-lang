# eyg-screen

The CLI and Cloud use this Linux helper for X11 screen capture, input
and guest windows.
From this directory run `CGO_ENABLED=0 go build -o eyg-screen .`. Add the
binary to PATH or configure the host with its absolute path in `EYG_SCREEN`.
Install Xvfb for virtual displays and the isolation tests in `go test ./...`.

The trusted host selects a mode and independently grants `capture` and
`input` at startup. Omitting either grant disables those commands.

- `eyg-screen local capture` attaches to an explicitly selected local
  `DISPLAY` such as `:1`, using `XAUTHORITY` or `$HOME/.Xauthority`.
  Permissions cover that entire X11 display, including other applications.
- `eyg-screen virtual capture input` creates a private 1280 × 720 Xvfb
  display with TCP disabled. Start it in a fresh private directory. The host
  gives trusted graphical clients the returned display name and the absolute
  path to the generated `Xauthority` file. Closing stdin ends the session and
  removes the file. Do not expose the authorization file to box programs.

For both display modes the first stdout line is the display name.
Send one request per line on stdin. Each response is one line. Errors
start with `error `.

| Request | Response |
| --- | --- |
| `capture` | `png WIDTH HEIGHT BASE64` |
| `move X Y`, `click X Y` | `ok` |
| `press KEY`, `type TEXT` | `ok` |

Capture reads the 24-bit root window. The limits are 4096 × 2160 pixels
in total and a 4 MiB PNG. Coordinates are screen pixels from the top left.
Click sends the primary mouse button. Type accepts 1–1024 printable ASCII
characters on the active keyboard layout. Press accepts one such character
or Enter, Tab, Backspace, Delete, Escape, Space, Home, End, PageUp, PageDown,
Left, Right, Up or Down. Input requires XTEST.

## WASI windows

The [WASI runner](../wasi_runner/README.md#optional-window-for-a-wasi-guest)
starts `eyg-screen window` for one guest-owned window. This mode uses a
separate binary pipe. It accepts RGBA frames at up to 60 per second and
returns window-local pointer events and key presses after activation.
The event queue holds up to 64 entries and may drop events if the guest
falls behind. Closing the pipe also closes a window waiting for input.
This mode has no screen capture or input injection commands.
