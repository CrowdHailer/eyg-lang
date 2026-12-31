# Screen on Linux

[Screen](../../guides/cli_effects_reference.md#screen) is a host effect.
There is no package to import. On the CLI, the Browser library and
[WASI windows](../../guides/wasi_exec.md#guest-windows) can share the local
display selected for Screen. Cloud supplies its own
[isolated display and policy gates](../../packages/cloud/browser.md#enable-screen-on-a-cloud-replica).

Run the CLI integration tests from the repository root with Go, Rust,
Gleam, Bun, Chromium, Xvfb and xauth. Use an ordinary user with Chromium
sandbox support. Always use a disposable display for these tests.

```sh
bin=$(mktemp -d)
packages/gleam_cli/bin/compile
export PATH="$PWD/packages/gleam_cli/dist:$bin:$PATH"
cargo build --locked --manifest-path packages/wasi_runner/Cargo.toml
export EYG_WASI_RUN="$PWD/packages/wasi_runner/target/debug/eyg-wasi-run"
go -C packages/screen build -o "$bin/eyg-screen" .
go -C packages/egress build -o "$bin/eyg-egress" .
go -C packages/egress build -o "$bin/eyg-fixture" ./integration
EYG_CHROMIUM="$(command -v chromium)" EYG_SCREEN="$bin/eyg-screen" \
  EYG_WINDOW=1 EYG_SCREEN_CAPTURE=1 EYG_SCREEN_INPUT=1 \
  xvfb-run -a -s '-screen 0 1280x720x24 -nolisten tcp' sh -ec '
    export EYG_SCREEN_DISPLAY="$DISPLAY"
    eyg-fixture eyg run dark/screen/test.eyg
    eyg-fixture eyg run dark/screen/window_test.eyg
  '
```

The offline gateway serves a test form and checks the browser's private
network restrictions. The first test checks form input and PNG captures.
The second runs [the same scenario as the Cloud terminal](./alongside.eyg).
It types into Chromium, clicks the WASI panel, types `a` and returns to
the form. Expect `ready`, `clicked` and `typed` from the guest. The test
checks for both repaints and verifies the final value in Chromium.
