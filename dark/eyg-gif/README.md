# Record the EYG TUI

Each demo is an executable `.eyg` file. [The recorder](index.eyg) uses `perform Exec`
to drive `eyg tui` in a private tmux session. XTerm renders the actual terminal
on an Xvfb display. ImageMagick captures the window and encodes the frames as a
looping GIF. There is no desktop recording, OCR or redrawing of terminal text.

## Set up on Linux

From the EYG repository root, [build the CLI](../../guides/install_from_source.md)
with the `Exec` effect. On Ubuntu or Linux Mint:

```sh
sudo apt install tmux xvfb xauth xterm imagemagick fonts-dejavu-core
./packages/gleam_cli/bin/compile
export PATH="$PWD/packages/gleam_cli/dist:$PATH"
```

Use an absolute `PATH` entry so the recorder and the shell it starts both find
the new binary. 

Pass `--cwd path` to select a different project.
Relative `--cwd` and `--out` paths are both resolved from the caller’s working directory.

Recorded commands run real effects.


## Write a demo

`record_shell` waits for the structural shell before step 1. On versions of
`eyg tui` that open chat, it dismisses the provider picker and runs `/shell`
before recording. Use `record` to start on the initial TUI screen instead.

The [agent demo](../../packages/website/src/website/routes/news/edition/12/agent.eyg) opens `/chat`, selects `glm-5.3:cloud` through
the TUI's `local` provider and types “How long is README.md?”. Local Ollama
forwards this model's requests, including tool results, to Ollama Cloud.
With Ollama signed in and the model listed by `ollama list`, run these commands
from the repository root to regenerate the GIFs alongside their scripts:

```sh
eyg packages/website/src/website/routes/news/edition/12/shell.eyg --captions
eyg packages/website/src/website/routes/news/edition/12/agent.eyg --captions --trace
```

The recording follows the live conversation, including errors and retries.
It skips idle spinner ticks, so playback timing differs from real time.

Save this as `add.eyg` in the repository root:

```eyg
let {record_shell, paste, key} = import "./dark/eyg-gif/index.eyg"
record_shell({
  name: "add", columns: 39, rows: 6, width: 1440,
  steps: [
    paste("!int_add(20, 22)", 2000, "Check the return type", "Integer"),
    key("Enter", 2200, "Run the expression", "= 42"),
  ]
})
```

```sh
eyg add.eyg --captions --preview --trace
```

The `name` field sets the output filename (`add.gif`). By default the recorder
writes to the current working directory. Use `--out path` to override it, or
use `gif.in_directory("out")` on the imported module to set a default directory
for a group of demos. Relative output paths start at the working directory.

`--captions` adds a tmux status row above the terminal with the caption and key.
`--preview` writes a vertical PNG strip with one screenshot per recorded frame.
`--eyg /absolute/path/to/eyg` selects the binary for the shell being recorded.

| Setting | How to choose |
| --- | --- |
| `columns` | 16–100 characters. Start at 39. Widen the terminal for long diagnostics. |
| `rows` | 3–38 lines including the shell status line. Try 6 for one expression or 9 to keep a multiline match and history visible. Captions get an extra row. |
| `width` | Final width in pixels, up to 4096. Height follows the window's aspect ratio. `--width 720` overrides this for a smaller export. |

### Steps

`key`, `paste` and `wait` take **input, milliseconds, caption, expected text**.

- `paste` inserts a whole expression using bracketed paste. The TUI is a
  structural editor: typing the same letters one at a time would invoke editing
  commands. To bind a variable, paste `let x = 3 todo` and press Enter. The
  trailing `todo` fills the expression slot after the binding.
- `key` sends a character or a tmux key name, e.g. `Enter`, `Space`, `Tab`,
  `Left`, `Right`, `Escape` or `BSpace`.
- `wait` sends no input. Its first argument is the timeout in milliseconds
  instead of a key. For example, `wait(120000, 3000, "The reply", "enter send")`
  waits up to two minutes for the agent to finish and holds the frame for three seconds.
- `watch(timeout, ms, caption, observe)` captures changes while the application
  works. `observe(screen)` returns `Frame(id)` to capture when `id` changes,
  `Done({})` to move to the next step, or `Error(reason)` to stop recording.
  Use a following `wait` to hold the finished screen.
- **Milliseconds** set the playback hold, in multiples of 10. Try 150 for a
  letter, 1500 for a command and 2500 for a result. `0` executes the step but
  omits the frame, useful for setup before the first visible step.
- **Caption** is a short description for `--captions` and `--trace`. Use `""`
  if you don't need one.
- **Expected text** is a literal substring of the TUI screen. For `key` and `paste`,
  the recorder waits up to eight seconds before taking the screenshot. Use `""` to
  skip the text check. `--trace` prints each screen, even for hidden steps.
  If text is clipped, increase `columns` or `rows`, not the GIF width or hold.
