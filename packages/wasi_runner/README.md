# eyg-wasi-run

The CLI and Cloud use this executable for `WasiExec`, `SpawnWasm` and
`SpawnWindow`. It implements a subset of WASI Preview 1. Each call gets a
new Wasmi instance. The host supplies the WebAssembly bytes directly.

```sh
cargo install --locked --path packages/wasi_runner
```

Make `eyg-wasi-run` available on the host PATH or set `EYG_WASI_RUN` to
the absolute path of the executable. Other CLI commands do not need Rust.

## Inputs

```text
eyg-wasi-run (--directory PATH | --root CID_HEX)
             --fuel N --max-memory N --max-output N --max-write N -- arguments...
```

The host selects one directory. The module sees it as `/`, along with its arguments and stdin. Argument zero is `main`.
Clocks read zero and random numbers come from a fixed seed. There is no network or environment.
Guest instructions consume fuel. Wasmi interprets validated modules with deterministic floating point and without a JIT.
The fixed random stream is unsuitable for secrets. A separate grant can make one window available to an interactive process.
The defaults allow two billion units of fuel, 256 MiB of linear memory, 32 MiB of file growth
(including a charge per new directory entry), and the first 8 MiB of each output stream.
These limits cover the guest. They do not bound all native compiler and host resources.

## File system

The **CLI** uses `--directory` with an absolute local path for `WasiExec`. The runner
performs each operation on disk before returning its result to the module.
Completed changes survive a trap or exhausted fuel. The runner rejects
symlinks and files with multiple hard links. Open files retain their identity
across renames.

**Cloud** uses `--root` with a UnixFS directory CID. The runner fetches and
verifies blocks on demand. It asks the host to check reads, listings and
changes against the same file gates as EYG code. A denied operation returns
`EACCES` to the module, which can recover and continue.

The module sees approved changes immediately. On normal exit, including a
nonzero status, Cloud verifies the final changes against the approvals and
publishes them together. A trap or exhausted fuel leaves the box unchanged.

## Protocol

Frames on stdin and stdout are prefixed with a 4 byte big endian length, the first byte is a tag. Frames are limited to 64 MiB including the tag.

| Direction | Tag | Body |
| --- | --- | --- |
| host → runner | `I` | stdin for the module, sent first |
| host → runner | `M` | WebAssembly bytes, up to 32 MiB, sent second |
| runner → host | `G` | a CID, the host answers `B` with the block or `N` if it is missing |
| runner → host | `C` | a file operation to check, the host answers `A` allowed or `X` denied |
| runner → host | `P` | a codec byte (`0x55` raw, `0x70` dag-pb) then a block to store |
| runner → host | `D` | the resulting directory CID after a normal exit |
| runner → host | `O`, `E` | stdout and stderr |
| runner → host | `R` | `exit <status>`, `out-of-fuel`, `trap <message>`, `mount-error <message>` or `invalid-module <message>` |

Only UnixFS mounts use `C`, `P` and `D`. Each `C` request starts with an
operation byte. Paths are UTF-8 names separated by `/`, relative to the
mount. Integers are big-endian.

| Operation | Remaining bytes |
| --- | --- |
| `r` read file | 64-bit file size, then path |
| `d` list directory | path |
| `w` write file | 16-bit path length in bytes, path, then the complete proposed contents |
| `m` create directory | path |
| `x` delete file or directory | path |

Creating or truncating a file checks an empty write. A partial edit that
retains original bytes also needs read permission. A rename checks both
paths and any descendants before moving anything.

The runner process exits nonzero only on host failure.

## Interactive processes

Prefix the runner arguments with `--interactive` for a process whose lifetime
belongs to the caller. Interactive guests require `--root` and use private
snapshots. Reads still pass the host's checks. Changes stay private and
are discarded when the guest ends.

The first `I` frame can contain initial stdin or be
empty. After instantiation and lookup of `_start`, the runner sends `Y` and
calls the entry point. Interactive guest reads and writes on the standard
streams return `EBUSY` in a WebAssembly start section. When the module
requests more stdin, the runner sends
`S`. Answer with an `I` chunk, or an empty `I` to signal end of guest input.
Output frames `O` and `E` arrive as writes occur, within the same cumulative
per-stream limits. Exit sends the usual filesystem result and `R` without
replaying that output. An error before startup can produce `R` without `Y`.

Keep the control pipe open until the final result. On Unix, closing it
cancels a running guest, including CPU-bound work. Interactive processes
still have the same memory, filesystem and lifetime fuel limits as commands.

`fixtures/interactive.wasm` echoes input as it arrives and exits at EOF.
Rebuild it with `wat2wasm fixtures/interactive.wat -o fixtures/interactive.wasm`.

## Optional window for a WASI guest

`--interactive --window` enables the EYG-specific `eyg_window` imports.
They extend the WASI Preview 1 command environment. A module importing them
fails at link time without the window grant. Guest arguments after `--`
cannot grant access.

The trusted host supplies a local X11 `DISPLAY`, `XAUTHORITY`, and the
`EYG_SCREEN` executable (default `eyg-screen`). The runner launches
[`eyg-screen window`](../screen) with private pipes. The guest never
receives X11 credentials, native handles, host paths or a desktop connection.
It can draw its own window and read events delivered to it. Screen capture
and input injection are separate EYG permissions.

The four functions take and return i32 values. A return of zero means
success. Failures use WASI errno values. All pointers refer to guest memory.

| Import | Operation |
| --- | --- |
| `open(x, y, width, height, title_ptr, title_len)` | Open once, with up to 128 UTF-8 title bytes and a maximum size of 1280 × 720. The window must fit on the display. |
| `present(ptr)` | Supply exactly width × height tightly packed RGBA pixels, top row first. Alpha is ignored. |
| `next_event(ptr)` | Wait for one event and write four little-endian u32 values giving kind, window-local x, y and detail. |
| `close()` | Release the window. It is also released when the process stops. |

Event kinds are 1 for button press (detail is the button), 2 for motion,
3 for key press (detail is an X11 keysym, ASCII for printable letters), and
4 for window closure. Focus the window by clicking it before typing.

The example in [window.wat](fixtures/window.wat) opens a panel at (840, 100)
and reports `ready`. Clicking inside changes the square from blue to orange
and reports `clicked`. Typing `a` turns it green and reports `typed`.
Rebuild with `wat2wasm fixtures/window.wat -o fixtures/window.wasm`.
