# Gleam compiler for WASI

[The example](examples/compile.eyg) uses `WasiExec` to format a small Gleam project,
compile it to JavaScript and print the source and generated module. The WASI command
wraps Gleam v1.19.2's `gleam-core` and `gleam-format` libraries.

[Compile and run the example from the CLI](../../guides/wasi_exec.md#compile-a-gleam-program)
using the bytes of your local build. The script formats files
in place, so the guide runs it on a copy of the project.

## Commands

Only modules under `/src` are compiled. There is no dependency resolution, so the
example project uses no external packages, including `gleam_stdlib`.

```text
gleam format              format every module in /src in place
gleam compile javascript  compile /src into /build
```
