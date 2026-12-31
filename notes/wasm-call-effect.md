---
name: WasmCall effect
description: Trade-offs in running WebAssembly as a pure function
date: 2026-12-31
---

- The module is passed as bytes and not a content identifier.
  This keeps the effect free of host state, at the cost of copying the module for each call.
- It is `Unchecked` by policy because a module without imports can only compute.
  It can still use CPU and memory, hosts limit the time but the CLI does not limit memory.
- Reaching the time limit returns `Error`, so the result of a slow call can differ between hosts.
- The CLI calls the function in a child process.
  Bun (1.4.5) does not terminate a worker that is in a WebAssembly loop, the promise from `terminate` never resolves.
