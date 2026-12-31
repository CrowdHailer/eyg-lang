# Run a WebAssembly command from the EYG CLI

`WasiExec` runs a WASI Preview 1 command and waits for it to finish.
Pass the WebAssembly program as a `Binary` in `module`, a working directory, a list of string
arguments and binary stdin. The command sees the directory as `/`.

## Compile a Gleam program

The [EYG example](../packages/wasm_gleam_compiler/examples/compile.eyg)
runs the WASI build of Gleam twice. It formats a copy of a
[two-module project](../packages/wasm_gleam_compiler/examples/hello/src/),
then compiles it to JavaScript. Both commands use the same directory.

Install Rust through rustup, Gleam, Bun, Clang with WebAssembly support
and LLVM tools including `llvm-ar`. Run from the repository root.

```sh
cargo install --locked --path packages/wasi_runner
packages/gleam_cli/bin/compile
export PATH="$PWD/packages/gleam_cli/dist:$PATH"
cd packages/wasm_gleam_compiler
./build.sh
cp target/wasm32-wasip1/release/gleam.wasm target/
cp -R examples/hello examples/compile.eyg target/
eyg run target/compile.eyg
bun -p "(await import('./target/hello/build/main.mjs')).main()"
```

The script reads `gleam.wasm` once and passes the bytes to both calls.
The paths are relative to the script. The guest only sees the `hello` directory.
The read limit is one byte over 32 MiB so oversized programs are rejected
instead of silently truncated.

```eyg
match perform ReadFile({path: "gleam.wasm", offset: 0, limit: 33554433}) {
  Ok(module) -> {
    perform WasiExec({
      module, arguments: ["format"], directory: "hello", stdin: !string_to_binary("")
    })
  }
  Error(reason) -> { Error(reason) }
}
```

The script prints the formatted source and generated JavaScript.
Bun runs the generated module and prints `Hello, EYG!`.

## Results and file access

A normal exit returns `Ok({exit: Int, stdout: Binary, stderr: Binary})`,
including when the exit code is nonzero. A trap, invalid module or
exhausted fuel returns `Error(reason)`.

The CLI performs each file operation before returning its result to the
guest. The guest can handle a failed operation and continue. Completed
changes remain on disk even if the guest later traps or runs out of fuel.

Use a dedicated directory of regular files without symlinks or hard links.
The guest has no sockets or environment variables. See the
[runner limits](../packages/wasi_runner/README.md) for fuel, memory,
file growth and output.
