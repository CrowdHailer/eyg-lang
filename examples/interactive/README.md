# One file viewer, ten coordination models

Open the [offline slides](../../guides/interactive.html) and the
[CLI effect contract](../../guides/cli_effects_reference.md#startinteractive).
The programs run on the actual EYG CLI, without an example-specific interpreter.

From the repository root with Gleam and Bun:

```sh
(cd packages/gleam_cli && gleam run -- script ../../examples/interactive/base.eyg ../../README.md)
```

With a CLI built from this tree, use `eyg script examples/interactive/actors.eyg README.md`.
Replace `actors` with any name below. `j`/`↓` moves down one line; `k`/`↑` moves
up. Resize the terminal, press `r` to reload and `q` to return the line number.
The script resolves paths from the current working directory. The demo reads
UTF-8 files up to 64 KiB and clips long lines by code point, not display cell.
Use `http:8080` instead of a file to GET `http://127.0.0.1:8080/` from your own
server. The response body is buffered before the size check. A 500 ms `Sleep`
changes the loading message without restarting the request. Reload during a
pending load keeps the same slot. Quit cancels all slots.

To switch from the structural shell, start `eyg tui` at the repository root,
paste this expression, wait for the imports, and press Enter:

```eyg
let viewer = import "examples/interactive/base.eyg"
viewer.tui("../../README.md")
```

`tui` accepts an absolute path or a path relative to the `ReadFile` in `viewer.eyg`.
`q` returns `Ok(line)` to the shell. The outer TUI remains the terminal owner.

## What belongs in EYG?

RTIC (Real-Time Interrupt-driven Concurrency) statically declares application tasks,
priorities and permitted resource accesses. A v2 software task admits one outstanding
invocation. Here a string ID gives that bound **per current slot**. EYG chooses the
set afresh after each event. The runtime owns the waits and one serialized commit;
libraries own the coordination policy. There is no MCU interrupt preemption,
static bound on the number of dynamically chosen IDs, or priority-ceiling analysis.

| Program | Lines | Complexity | Coordination added over the shared domain |
| --- | ---: | ---: | --- |
| [base](base.eyg) | 12 | 1 | Select the next ready action, retain the other waits. |
| [elm](elm.eyg) | 17 | 1 | A program adapter connects pure update, view and subscriptions. |
| [signals](signals.eyg) | 42 | 7 | Track reads and invalidate one observer. A one-row terminal drops its page dependency. |
| [csp](csp.eyg) | 31 | 4 | One synchronous request/ack channel. The producer resumes only after an available receiver accepts. |
| [actors](actors.eyg) | 43 | 7 | UI sends frames to a display actor with private state, FIFO mailbox and scheduled turns. |
| [promises](promises.eyg) | 42 | 7 | Register subscribers, resolve once, retain the result. Reload installs a fresh cell. |
| [rtic](rtic.eyg) | 33 | 4 | Defer publication by one turn so already-ready keys take precedence. |
| [pubsub](pubsub.eyg) | 32 | 4 | Broadcast a frame to independent title and body subscribers. |
| [join](join.eyg) | 41 | 6 | Consume a latest-model token and a redraw permit together. |
| [stm](stm.eyg) | 35 | 6 | One store, commit or retry; a snapshot waits for dimensions. |

Scores exclude the same [viewer](viewer.eyg) (157 lines, complexity 28) for all ten.
Count nonblank, non-comment lines. Complexity is a reproducible proxy: 1 plus the
number of `match`, `!fix`, `!list_fold` and `handle` sites. It measures explicit
control constructs, not speed or the difficulty of reasoning about ordering.
These are small working subsets. In particular there is no isolated Erlang VM,
arbitrary channel network, parallel STM conflict detection or reactive graph engine.

[wait.eyg](wait.eyg) also implements `race` and `both` for finite computations.
Neither **alone** can run this viewer: racing each key cancels the load, and
waiting for both delays the key. Keeping the other task listed implements the
missing non-destructive select. A promise is the retained result of the load;
delivering it to subscribers still needs that same source of readiness.

## Reproduce

```sh
(cd packages/gleam_cli && gleam build --target javascript --warnings-as-errors)
bun test examples/interactive/verify.test.mjs
bun examples/interactive/scores.mjs
```

The tests use Bun's PTY support (Bun 1.3.10 on Linux), a loopback HTTP server,
and `check -c` on each **invocation** so callback types are checked against the host.
