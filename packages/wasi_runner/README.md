# eyg-wasi-run

The CLI uses this executable for `WasiExec`. It implements a subset of WASI Preview 1. Each call gets a
new Wasmi instance.

```sh
cargo install --locked --path packages/wasi_runner
```

Make `eyg-wasi-run` available on the host PATH or set `EYG_WASI_RUN` to
the absolute path of the executable. Other CLI commands do not need Rust.

## One invocation

Loam starts `eyg-wasi-run DIRECTORY [ARG...]`. The guest sees `main` as argv[0]. The first four bytes of
stdin give the module length in big-endian order. The module (up to
32 MiB) and guest stdin (up to 64 MiB) follow.

On success, the runner writes the signed 32-bit guest exit code in
big-endian order followed by guest stdout. Guest stderr goes to stderr.
A nonzero runner status indicates a failure such as a trap or invalid
module, with the reason on stderr.

## Limits and file access

The host selects one directory. The module sees it as `/`, along with its arguments and stdin.
Clocks read zero and random numbers come from a fixed seed. There is no network or environment.
Guest instructions consume fuel. Wasmi interprets validated modules with deterministic floating point and without a JIT.
The fixed random stream is unsuitable for secrets.
The defaults allow two billion units of fuel, 256 MiB of linear memory, 32 MiB of file growth
(including a charge per new directory entry), and the first 8 MiB of each output stream.
These limits cover the guest. They do not bound all native compiler and host resources.

## File system

The runner performs each operation on disk before returning its result to the module.
Completed changes survive a trap or exhausted fuel. The runner rejects
symlinks and files with multiple hard links. Open files retain their identity
across renames.
