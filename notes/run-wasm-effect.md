---
name: RunWasm effect
description: Why cloud boxes run WebAssembly through a new, deterministic effect and the trade-offs taken in the prototype.
date: 2026-12-21
---

`RunWasm` is a new effect, implemented by cloud boxes and the CLI.
No existing effect can run code that is not EYG, and the effect is general: any WASI command
(compilers, formatters, image tools, databases) becomes usable from EYG without adding an effect per tool.

Modules are named by the CID of their bytes, not a path, so a script cannot be changed by editing a file.
Any file written to a box is stored as a raw block, so uploading a module is just writing a file.
The CID is a single sha256 raw block, it does not match `ipfs add`, which chunks files over 256KiB.

## Deterministic, so it is not a wait

Durable terminals split effects in two.
Those known from the code and the file system answer in place and are run again on replay.
Those that are not, requests, clocks, randomness, sleeps and secrets, end a segment, merge its changes and are recorded.

A run is made a function of its inputs so it is the first kind, like reading a file.
A wait would split a segment, so code could not write sources, compile them and write more as one atomic change.
`eyg-wasi-run` fixes clocks and randomness and bounds work with fuel; a time limit would end runs at different points on different machines.

The file system is virtual, served block by block from the store, so nothing about the host's disk can leak in.
Nothing is remembered, a replay runs the module again; remembering results by the hash of the inputs is an optimisation that can be added later.
Fuel use per instruction can change with wasmtime versions, so a run near its limit might stop differently after an upgrade.

Failures of the host, a missing block or the runner not starting, fail the code and are not answers.
A missing module is such a failure as it may be written later.

## Same checks as EYG code

A module's file access passes the same policy gates as the effects EYG code would perform to do the same.
Reads are checked as they happen, a file as `ReadFile` of its whole contents, a directory as `ReadDirectory`.
Writes are checked when the module exits, as the `WriteFile`, `DeleteFile` and `MakeDirectory` effects that turn
the directory it was given into the one it left, so a gate sees final contents not partial writes.
Files a module creates and removes during a run never reach the box and are not checked.
A denied write discards the whole run, the module has already finished so it cannot be told.
A module cannot be given a mocked answer or a changed input, so `Mock` and a changed `Pass` deny.
Metadata, whether a path exists and its size, is not checked: EYG has no effect for it, so there is no gate to apply.

Durable terminals belong to the box's owner and apply no policy, so their modules are not checked either.
Ephemeral terminals check with their policy, where a gate that performs effects fails as it does for EYG code.
A run in an ephemeral terminal publishes its root as a new revision, merged with any revisions since it started.

## Other trade-offs

The module sees one box directory as `/`, and that directory is replaced by whatever the module leaves behind if it exits.

The runner is a separate process, a NIF would avoid framing every block but can crash the BEAM.
The host checks that the CID the runner reports was one it stored or sent, so a bug in the runner's encoding cannot reference missing blocks.

## On the CLI

The CLI is a Bun binary, so it cannot ship wasmtime without also shipping a native runner per platform.
`loam/wasm_ffi.mjs` ports the runner's WASI imports to JavaScript instead, with the same fixed answers.
Bun's own `node:wasi` was not used: it reads the real disk, clocks and randomness, outside `system.Effect`.

JavaScript engines cannot meter instructions, so there is no fuel.
The run is in a Worker that is stopped after a timeout, so where a long run stops depends on the computer.
A timeout is an error, the same as running out of fuel. Rewriting modules to count their own work was rejected:
its counts would not match wasmtime's, so a run close to the limit could pass in one runtime and fail in the other.
NaNs are not canonicalised and memory is checked only when the module calls WASI,
so a module that inspects NaN bits or grows memory without calling WASI can behave differently.

Modules are found in `<data dir>/eyg/wasm/<cid>`, added with `eyg wasm add`, and checked against their CID on each run.
The hub only stores EYG source, and searching the disk for a module would be slow and depend on the machine.

The directory is read into memory before the run, rather than file by file as it is used.
That is simpler than serving reads to the Worker synchronously, but large directories cost memory.
Changes are written back with the CLI's file effects; the CLI has no policy, so there are no checks,
and writing back is not atomic.
