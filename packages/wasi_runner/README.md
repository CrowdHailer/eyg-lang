# eyg-wasi-run

Runs a WASI (preview 1) command against a directory in a box's content addressed store,
so its result depends only on its inputs.
Cloud boxes use it for the `RunWasm` effect, see [`cloud/wasm`](../cloud/src/cloud/wasm.gleam).
The CLI runs modules with a JavaScript port of the WASI imports, [`loam/wasm_ffi.mjs`](../loam/src/loam/wasm_ffi.mjs);
change both together so a module sees the same machine in each.

```sh
cargo build --release
```

## Inputs

```text
eyg-wasi-run --module <cid hex> --root <cid hex> --fuel N --max-memory N --max-output N --max-write N
             [--cache DIR] [--argv0 NAME] -- arguments...
```

The module sees the directory `--root` as `/`, its arguments and stdin, nothing else.
Clocks read zero, random numbers come from a fixed seed, there is no network or environment.
Work is bounded by fuel, not time, NaNs are canonicalised and relaxed SIMD is deterministic.

## File system

WASI is implemented over UnixFS blocks, nothing is read from or written to the host's file system.
Blocks are fetched from the host by CID the first time the module touches them and their hash is checked,
so a large tree costs only what is read.
Inode numbers are given in the order files are seen, timestamps are zero, directories list in name order
and there are no symlinks or hard links.
Writes are held in memory up to `--max-write` bytes.

Reading a file or listing a directory is checked with the host first, so the host can apply the same policy as for EYG code.
A file is checked as a read of its whole contents, `r` then its size as a 64 bit big endian integer then its path,
a directory as `d` then its path; paths are relative to `/` with segments joined by `/`.
A denial is `EACCES` for the module. The policy is pure so each check is asked for once.
Writes are not checked here, the host checks the changes when the module exits.

When the module exits, only blocks the host does not already have are sent, then the CID of the new root.
Unchanged subtrees keep their CIDs and are never sent.

## Protocol

Frames on stdin and stdout are prefixed with a 4 byte big endian length, the first byte is a tag.

| Direction | Tag | Body |
| --- | --- | --- |
| host → runner | `I` | stdin for the module, sent first |
| runner → host | `G` | a CID, the host answers `B` with the block or `N` if it is missing |
| runner → host | `P` | a codec byte (`0x55` raw, `0x70` dag-pb) then a block to store |
| runner → host | `C` | a read to check, the host answers `A` allowed or `X` denied |
| runner → host | `D` | the CID of the directory left behind, only after an exit |
| runner → host | `O`, `E` | stdout and stderr |
| runner → host | `R` | `exit <status>`, `out-of-fuel`, `trap <message>` or `invalid-module <message>` |

This process exits non zero only when the module could not be run because of the host.
Compiled modules are cached in `--cache` by the module's CID and wasmtime's compatibility hash.
