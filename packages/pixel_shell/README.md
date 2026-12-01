# Pixel structural shell

Stock Android 10 HOME activity for the original Pixel. Like `origin/agent`'s
`packages/eyg_pi`, Android supplies the hardware drivers and starts EYG. The
local WebView runs xterm.js. `eyg/cli/tui/state` handles input and execution;
`eyg/cli/tui/view` renders the same styled terminal cells as `eyg tui`. Tap the
terminal to type. Press `n`, type `42`, press Enter to accept the integer, and
Enter again to execute. Arrow keys navigate structure/history; `p` opens the
effect picker. Type to filter, then tap a suggestion or enter its name. The
shell uses the Android keyboard without an extra row of keys. Pasted EYG enters
the TUI as bracketed paste. `@` lists registry releases. The shell pulls the
public ledger at startup and after joining Wi-Fi, and verifies each fetched
module's content ID before evaluation. Local file imports are unavailable.
History, registry cache and bindings last for the session only.

## Android effects

These host capabilities expose Android services unavailable to pure EYG. Each
returns `Ok(value)` or `Error(message)` and resumes the suspended evaluation.

| Example | Success value |
| --- | --- |
| `perform WifiList({})` | Sorted, unique visible SSID strings; may use cached scan results when throttled. |
| `perform WifiConnect({name: "my-ssid", password: "my-passphrase"})` | SSID after association and IPv4 configuration; empty password for open networks. |
| `perform WifiScan({})` | Opens the Android Settings Wi-Fi QR scanner. Scan a Wi-Fi sharing code to join; returns the SSID once connected, or `Error` on cancellation or timeout. |
| `perform TakePhoto({})` | A local MediaStore content URI after the user takes and accepts a full-resolution photo in the camera app. |

Wi-Fi must be enabled, with location enabled and location permission granted.
Connection supports open and WPA/WPA2 personal networks. This private APK targets
API 28 intentionally: on the stock Android 10 Pixel it can configure the actual
system Wi-Fi connection rather than an app-only network. The Android Wi-Fi
service stores successful configurations. TUI history may contain credentials
in the submitted expression until the session ends. Photos are local, not uploaded.

## Build and launch

Requires Gleam, Node/npm, JDK 11, make, zip, Android platform 29 and build-tools
30.0.3. From this directory run `make test` and `make apk` with `ANDROID_HOME`
set (or set `API` to android.jar and `SDK` to the build-tools directory).
The APK is debug-signed. From an authorised ADB host:

```sh
adb -d install -r build/apk/eyg-shell.apk
adb -d shell cmd package set-home-activity run.eyg.pixel/.Shell
adb -d shell input keyevent KEYCODE_HOME
```

After reboot it is the Home screen, subject to Android's normal lock and setup
screens. Use Android Settings → Apps → Default apps → Home app to switch back.
A factory reset removes the app and Home selection; install it **after** reset.
