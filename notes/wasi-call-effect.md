---
name: WasiCall effect
description: Trade-offs in running WASI commands as a pure function
date: 2026-12-31
---

- The module is passed as bytes and not a content identifier.
  This keeps the effect free of host state, at the cost of compiling the module for each call.
- It is `Unchecked` by policy because a command can only compute.
- The CLI runs the command in its own process, without limits on time or memory.
  A command that does not finish blocks the CLI, including the TUI.
  Bun (1.4.5) does not terminate a worker that is in a WebAssembly loop, so a time limit needs a child process.
