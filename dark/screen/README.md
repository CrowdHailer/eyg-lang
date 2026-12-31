# Screen on Linux

[Screen](../../guides/cli_effects_reference.md#screen) is a host effect.
There is no package to import. On the CLI, the Browser library can launch
Chromium on the local display selected for Screen.

To run the CLI integration test from the repository root, install Go,
Chromium, Xvfb and xauth. Put the current EYG CLI on PATH. Use an ordinary
user with Chromium sandbox support.

```sh
bin=$(mktemp -d)
go -C packages/screen build -o "$bin/eyg-screen" .
go -C packages/egress build -o "$bin/eyg-egress" .
go -C packages/egress build -o "$bin/eyg-fixture" ./integration
PATH="$bin:$PATH" EYG_CHROMIUM="$(command -v chromium)" \
  EYG_SCREEN_CAPTURE=1 EYG_SCREEN_INPUT=1 \
  xvfb-run -a -s '-screen 0 1280x720x24 -nolisten tcp' sh -c '
    export EYG_SCREEN_DISPLAY="$DISPLAY"
    exec eyg-fixture eyg run dark/screen/test.eyg
  '
```

The offline gateway serves a test form and checks the browser's private
network restrictions. The test clicks the form, types text and presses
Enter. It checks the DOM and the change between two PNG captures.
