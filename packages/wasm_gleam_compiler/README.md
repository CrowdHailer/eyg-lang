# Gleam compiler for WASI

The Gleam compiler and formatter (v1.19.2) built as a WASI command so that it can run inside an EYG cloud box.

This is a prototype for running any program compiled to WebAssembly in a box.
WebAssembly hides the chip architecture, the same module bytes run on x86 and ARM hosts,
so a module can be referenced, cached and shared by the hash of its bytes.

## Build

```sh
./build.sh
```

The toolchain is pinned in `rust-toolchain.toml` and dependencies in `Cargo.lock`.
Host paths are remapped so the same inputs produce the same bytes on any machine; `build.sh` prints the CID of the result.

Gleam's own `compiler-wasm` crate targets the browser with wasm-bindgen and needs JavaScript glue.
This crate wraps the same `gleam-core` and `gleam-format` libraries with a WASI `main` so that it only imports `wasi_snapshot_preview1`.

## Usage

The project directory is mounted as `/`.

```text
gleam format                       format every module in /src in place
gleam format --stdin               format source from stdin to stdout
gleam compile [javascript|erlang]  compile /src into /build
```

Only modules in `/src` are compiled, there is no dependency resolution, so `gleam_stdlib` and other packages are unavailable.
The JavaScript target writes `gleam_prelude.mjs` next to the output so it runs as is.

It can also be run locally with [wasmtime](https://wasmtime.dev/).

```sh
wasmtime run --dir examples/hello::/ target/wasm32-wasip1/release/gleam.wasm compile
```

## Running in a box

Cloud boxes run modules with the `RunWasm` effect, implemented in [`cloud/wasm`](../cloud/src/cloud/wasm.gleam) with [`eyg-wasi-run`](../wasi_runner/).

```eyg
perform RunWasm({
  module: "bafkrei...",
  arguments: ["compile", "javascript"],
  directory: "/hello",
  stdin: !string_to_binary("")
})
```

`examples/compile.eyg` formats and compiles `examples/hello`.
With the cloud's local services running and `eyg-wasi-run` on the `PATH`, from `packages/cloud`:

```sh
(set -a; source .env.local; set +a; gleam dev box run ../wasm_gleam_compiler/examples/compile.eyg \
  ../wasm_gleam_compiler/target/wasm32-wasip1/release/gleam.wasm:/bin/gleam.wasm \
  ../wasm_gleam_compiler/examples/hello/src/main.gleam:/hello/src/main.gleam \
  ../wasm_gleam_compiler/examples/hello/src/hello/greet.gleam:/hello/src/hello/greet.gleam)
```

Writing `gleam.wasm` anywhere in the box stores its bytes as a block, after that the module is referenced only by its CID.
