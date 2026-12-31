# Run a WebAssembly command from an EYG script

`WasiExec` waits for a WASI command to finish. Give it a directory and it
can work on the files inside. Start with a Rust command that writes `hello.txt`.
The CLI writes the file before control returns to the Rust program.

## Prepare the CLI

With Rust installed through rustup, Gleam and Bun, run these commands
from the repository root. The last two commands prepare the example directory.

```sh
cargo install --locked --path packages/wasi_runner
packages/gleam_cli/bin/compile
export PATH="$PWD/packages/gleam_cli/dist:$PATH"
rustup target add wasm32-wasip1
cd examples/wasi/hello
mkdir -p work
```

## Write a file in Rust

The whole command is [hello.rs](../examples/wasi/hello/hello.rs).

```rust
fn main() -> std::io::Result<()> {
    std::fs::write("hello.txt", "hello\n")
}
```

Compile it for WASI Preview 1.

```sh
rustc --target wasm32-wasip1 -O hello.rs -o hello.wasm
```

The caller supplies the complete WebAssembly program as a `Binary`.
The script below reads it from disk. If you already have the bytes, pass
them directly. The read limit is one byte over the 32 MiB maximum so an
oversized file is rejected even if its first 32 MiB form a valid module.

## Write the EYG script

Save this as [hello.eyg](../examples/wasi/hello/hello.eyg). The CLI calls
the [`script` function](writing_scripts.md) at the bottom with the command
line arguments. The first two identify the module and the working directory.
`WasiExec` passes the remaining arguments to the module with empty standard
input.

```eyg
let argument = (args) -> {
  match !list_pop(args) {
    Ok(item) -> { item }
    Error(_) -> { !never(perform Abort("Usage: eyg script hello.eyg MODULE.wasm DIRECTORY [ARGS...]")) }
  }
}

let text = (bytes) -> {
  match !string_from_binary(bytes) {
    Ok(value) -> { value }
    Error(_) -> { !never(perform Abort("Expected UTF-8 output")) }
  }
}

let run = (args) -> {
  let {head: path, tail: rest} = argument(args)
  let module = match perform ReadFile({path, offset: 0, limit: 33554433}) {
    Ok(bytes) -> { bytes }
    Error(reason) -> { !never(perform Abort(reason)) }
  }
  let {head: directory, tail: arguments} = argument(rest)
  match perform WasiExec({module, directory, arguments, stdin: !string_to_binary("")}) {
    Error(reason) -> { !never(perform Abort(reason)) }
    Ok({stdout, stderr, exit}) -> {
      let _ = perform StandardOut(text(stdout))
      let _ = perform StandardError(text(stderr))
      exit
    }
  }
}

{script: (args) -> {
  handle Abort((reason, _) -> {
    let _ = perform StandardError(!string_append(reason, "\n"))
    1
  }, (_) -> { run(args) })
}}
```

The script's `text` helper decodes the captured bytes as UTF-8. A nonzero
exit still returns `Ok` and the script forwards that status. If the module
traps, the script prints the error and returns 1.

```sh
eyg check hello.eyg
eyg script hello.eyg hello.wasm work
cat work/hello.txt
```

You should see `hello`. The CLI resolves `work` relative to the script.
The command sees that directory as `/`, so its `hello.txt` appears at
`work/hello.txt`. Running it again replaces that file.

## Write a command in WebAssembly text

[hello.wat](../examples/wasi/hello/hello.wat) exports `_start` and calls
the WASI function `fd_write` to print six bytes to standard output.
The two stores describe the location and length of the greeting.
The first argument to `$write` selects standard output.

```wat
(module
  (import "wasi_snapshot_preview1" "fd_write"
    (func $write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 16) "hello\0a")
  (func (export "_start")
    ;; A single buffer starts at byte 16 and contains six bytes.
    (i32.store (i32.const 0) (i32.const 16))
    (i32.store (i32.const 4) (i32.const 6))
    ;; Write it to stdout (fd 1), putting the number written at byte 8.
    (if (call $write (i32.const 1) (i32.const 0) (i32.const 1) (i32.const 8))
      (then unreachable))))
```

Assemble it with [WABT](https://github.com/WebAssembly/wabt)'s
`wat2wasm` and run it with the same script.

```sh
wat2wasm hello.wat -o hello-text.wasm
eyg script hello.eyg hello-text.wasm work
```

This time the script prints `hello` directly. The file is untouched.

## Compile a Gleam program

Use the same `hello.eyg` script to run a larger command. The
[WASI compiler](../packages/wasm_gleam_compiler/) packages Gleam 1.19.2's
compiler and formatter for WASI Preview 1. It reads a project's `src`
directory and writes generated modules to `build`. It cannot fetch
dependencies, so the [example project](../packages/wasm_gleam_compiler/examples/hello/src/)
uses just two local modules.

```gleam
import hello/greet

pub fn main() {
  greet.hello("EYG")
}
```

Return to the repository root with `cd ../../..` if you followed the examples
above. The compiler build needs rustup, Cargo, Clang with WebAssembly support
and `llvm-ar` on your PATH. On Debian the last two come from the `clang`
and `llvm` packages. Build the compiler once, then pass its file path, the project
directory and the compiler arguments to EYG.

```sh
tool=packages/wasm_gleam_compiler
"$tool/build.sh"
compiler="$PWD/$tool/target/wasm32-wasip1/release/gleam.wasm"
eyg script examples/wasi/hello/hello.eyg "$compiler" "$PWD/$tool/examples/hello" compile javascript
```

When `WasiExec` returns, the JavaScript is ready. Run the generated
`main` function with Bun.

```sh
bun -p "(await import('./$tool/examples/hello/build/main.mjs')).main()"
```

Expected output is `Hello, EYG, from Gleam compiled inside a box`.

## Check the exit status and output

The included echo command writes a file and exits with status 3. From the
repository root run

```sh
mkdir -p work
cp packages/wasi_runner/fixtures/echo.wasm work/
```

Save this as `echo.eyg` in the repository root and run `eyg run echo.eyg`.

```eyg
let result = match perform ReadFile({path: "work/echo.wasm", offset: 0, limit: 33554433}) {
  Ok(module) -> {
    perform WasiExec({module, arguments: [], directory: "work", stdin: !string_to_binary("hello")})
  }
  Error(reason) -> { Error(reason) }
}
match result {
  Ok(output) -> { perform StandardOut(!int_to_string(output.exit)) }
  Error(reason) -> { perform StandardError(reason) }
}
```

This fixture echoes up to 64 bytes to `output.stdout`, writes `work/out.txt`
and deliberately exits with status 3. The result is
`Ok({exit: Int, stdout: Binary, stderr: Binary})` even on a nonzero exit.
A trap, invalid module or exhausted fuel returns `Error(reason)`. A host
failure may stop the run.

In the CLI each file operation runs directly in the selected directory.
The command receives the result or a WASI error code at that call.
If the command later traps or runs out of fuel, earlier changes remain
on disk. This includes creating or truncating a file when opening it.

## In a box

Place the program in the box as a regular file. The script needs permission
to read it as well as permission to run it. Start
the [local services](../packages/cloud/CONTRIBUTING.md), then from
`packages/cloud` try the same file against a fresh local box filesystem.

```sh
source .env.local
gleam dev box run ../../echo.eyg ../wasi_runner/fixtures/echo.wasm:/work/echo.wasm
```

In a terminal use an existing box directory. The owner has access to the
box files. A named policy must opt in with `wasi_exec`. Restrict that gate to
the programs and directories the program needs.

Cloud checks reads, directory listings and changes against the corresponding
file gates as they happen. A denial returns `EACCES` to the command, which
can recover and try another path. A gate that redirects an operation or
supplies mock data cannot authorize it for a module.

The command sees its approved changes immediately. Cloud publishes them
together on normal exit, including the echo example's exit status of 3.
A trap or exhausted fuel leaves the box directory unchanged.

## What the guest receives

- Argument zero is `main`. Arguments
  are literal strings. No shell is involved.
- Only the selected directory appears at `/`. The CLI resolves relative
  paths from the source. Use a dedicated directory of regular files
  without symlinks or hard links.
- There are no guest sockets, host paths, environment variables or display.
  Clock values are zero. Random bytes repeat and are unsuitable for secrets.
- The CLI and Cloud share [runner limits](../packages/wasi_runner/README.md)
  on fuel, memory, file growth and output.

Use `Exec` for a trusted installed host command in the CLI. It shares its
launcher with `Spawn` and keeps its own policy gate. Cloud has no host shell.

## Interactive commands

Use `SpawnWasm` for a process that must stay alive across effects. Copy
the [interactive echo fixture](../packages/wasi_runner/fixtures/interactive.wasm)
to `interactive.wasm` beside your script or in your box. Create the `work` directory.

```eyg
let check = match {
  Ok(value) -> { value }
  Error(reason) -> { !never(perform Abort(reason)) }
}
let process = check(perform SpawnWasm({
  module: check(perform ReadFile({path: "interactive.wasm", offset: 0, limit: 33554433})),
  arguments: [], directory: "work"
}))
let _ = check(perform ProcessWrite({
  process, fd: 0, content: !string_to_binary("hello\n")
}))
let line = check(perform ProcessRead({
  process, fd: 1, until: 10, timeout: 5000, limit: 64
}))
let _ = check(perform ProcessStop(process))
line
```

The runner is ready before spawn returns. Read stdout on descriptor 1 or
stderr on 2. Reads consume the delimiter and return the preceding bytes.
Write an empty binary to stdin to send EOF. Stop releases the handle.
Handles expire with the execution session, including on halt or error.
Cloud allows four handles per session and limits each read to 12 seconds.
The module's fuel and output budgets apply across its entire lifetime.

`SpawnWasm` and `SpawnWindow` each receive a private filesystem snapshot.
Their writes disappear when the guest ends. Use `WasiExec` to keep changes.

In Cloud the process gates are `spawn_wasm`, `process_read`, `process_write`
and `process_stop`. The `wasi_exec` gate must also approve the module, arguments
and directory with empty initial stdin. The mounted files still pass read
checks. Cloud process handles cannot launch native commands or address
another session's pipes.

## Guest windows

Use `SpawnWindow` for a WASI command that draws a window and responds
to events. It takes the same arguments as `SpawnWasm` and returns the
same kind of process handle. The snapshot and lifetime rules above apply.
For the [example panel](../packages/wasi_runner/fixtures/window.wat),
copy `packages/wasi_runner/fixtures/window.wasm` beside the script. This example
waits for the first frame and returns its acknowledgement.

```eyg
let started = match perform ReadFile({path: "window.wasm", offset: 0, limit: 33554433}) {
  Ok(module) -> { perform SpawnWindow({module, arguments: [], directory: "work"}) }
  Error(reason) -> { Error(reason) }
}
match started {
  Error(reason) -> { Error(reason) }
  Ok(process) -> {
    let first = perform ProcessRead({
      process, fd: 1, until: 10, timeout: 5000, limit: 64
    })
    let _ = perform ProcessStop(process)
    first
  }
}
```

To interact with the panel, wait for `ready` on stdout, then issue further
commands before `ProcessStop` in the same run. The panel reports `clicked`
after repainting orange and `typed` after receiving `a` and repainting green.
See the [complete CLI test](../dark/screen/README.md).

- On Linux install [eyg-screen](../packages/screen/README.md), set
  `EYG_WINDOW=1` and select a disposable X11 display with
  `EYG_SCREEN_DISPLAY` (for example `:1`).
- In [Cloud](../packages/cloud/browser.md#running-a-wasi-window), set
  `EYG_WINDOW=1` on the host and grant `window` in addition to the
  interactive command gates. The box session supplies a private display.

Window access is independent of Screen capture, Screen input and Browser.
The guest uses the [`eyg_window` extension](../packages/wasi_runner/README.md#optional-window-for-a-wasi-guest)
to present RGBA frames in one window up to 1280 × 720 and receive local
events. Standard WASI Preview 1 lacks these imports. `WasiExec` and
`SpawnWasm` remain headless even when the host enables windows.
