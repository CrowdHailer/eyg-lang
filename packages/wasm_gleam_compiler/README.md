# Gleam compiler for WASI

[The example](examples/compile.eyg) uses `WasiExec` to format a small Gleam project,
compile it to JavaScript and print the source and generated module. The WASI command
wraps Gleam v1.19.2's `gleam-core` and `gleam-format` libraries.

[Compile and run the example from the CLI](../../guides/wasi_exec.md#compile-a-gleam-program)
using your local compiler build. The steps below also format the source
and print the generated module.

## Run locally

Install [eyg-wasi-run](../wasi_runner/) and use a CLI with `WasiExec`.
Install rustup, Clang with WebAssembly support and LLVM tools (`llvm-ar`).
From `packages/wasm_gleam_compiler`, run

```sh
./build.sh
cp target/wasm32-wasip1/release/gleam.wasm target/
```

The build pins the Rust toolchain and dependencies and remaps host paths.

Formatting rewrites files in place. Run the example on a copy to preserve the original.

```sh
cp -R examples/hello examples/compile.eyg target/
eyg run target/compile.eyg
```

The guest sees the script's sibling `hello` directory as `/`. Output appears in
`target/hello/build`, including `gleam_prelude.mjs` for JavaScript.

## Run in a local Cloud box

Start the local [Cloud services](../cloud/CONTRIBUTING.md#local-setup) and put `eyg-wasi-run` on the host PATH.
From the same shell as above, seed the box with the same
module and project. The example reads the module from the box with `ReadFile`.

```bash
(
  cd ../cloud
  source .env.local
  tool=../wasm_gleam_compiler
  gleam dev box run "$tool/examples/compile.eyg" \
    "$tool/target/wasm32-wasip1/release/gleam.wasm:/gleam.wasm" \
    "$tool/examples/hello/src/main.gleam:/hello/src/main.gleam" \
    "$tool/examples/hello/src/hello/greet.gleam:/hello/src/hello/greet.gleam"
)
```

## Commands

Only modules under `/src` are compiled. There is no dependency resolution, so the
example project uses no external packages, including `gleam_stdlib`.

```text
gleam format              format every module in /src in place
gleam compile javascript  compile /src into /build
```
