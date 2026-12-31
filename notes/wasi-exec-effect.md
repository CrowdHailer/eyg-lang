---
name: WasiExec effect
description: Trade-offs in giving WASI commands a live directory
date: 2026-12-31
---

- It is a separate effect from `WasiCall`, which stays pure and `Unchecked`.
  A command can read secret files in its directory, so the overlay policies deny it even for writable roots.
- Paths are resolved in JavaScript, one part at a time, as Node and Bun have no `openat`.
  A command cannot make symbolic links, so it cannot race this check itself.
  Another program changing links in the directory at the same time could.
- Creating symbolic links is refused as other programs would follow them out of the directory.
- Modification times must be from the host.
  Gleam compares them to find changed files, with a fixed time it reused the output of old source.
- A directory that is renamed while the command has it open is not found by that descriptor.
