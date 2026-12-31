---
name: CLI effects reference
description: Reference for effects implemented by the eyg CLI .
---

EYG separates the **declaration** of an effect (in your script:
`perform Foo(...)`) from its **implementation** (provided by the runner).
The CLI in this repository ([`packages/gleam_cli`](../packages/gleam_cli/))
implements the effects below.

## File system

Relative filesystem paths are resolved from the directory of the source expression that performs the effect.
Inline code, code from stdin and the REPL resolve relative paths from the current working directory.
Shared and published modules have no source directory, a relative path from them will always fail.
Use `perform CWD({})` to build an absolute path for reading relative to a script's running location.

### `ReadFile`

Read a slice of a file at a given byte offset.

```eyg
match perform ReadFile({path: "data.txt", offset: 0, limit: 1000000}) {
  Ok(bytes) -> {
    match !string_from_binary(bytes) {
      Ok(text) -> { text }
      Error(_) -> { !never(perform Abort("not valid utf-8")) }
    }
  }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

| Field | Type | Notes |
|---|---|---|
| `path` | `String` | Absolute or relative to the source expression's directory |
| `offset` | `Integer` | Byte offset to start reading from |
| `limit` | `Integer` | Maximum bytes to read |

Returns `Result(Binary, String)`.

### `WriteFile`

Overwrite a file with new contents (creating it if necessary).

```eyg
perform WriteFile({path: "out.txt", contents: !string_to_binary("hello")})
```

Returns `Result({}, String)`.

### `DeleteFile`

Delete a file at the given path. Deleting a file that does not exist
is an error, surfaced via the `Result` return type — callers that
want delete-idempotency should match `Error(_)` and ignore.

```eyg
perform DeleteFile("scratch.txt")
```

Returns `Result({}, String)`.

### `AppendFile`

Append bytes to a file. Safe for concurrent appends.

```eyg
perform AppendFile({path: "log.txt", contents: !string_to_binary("a line\n")})
```

Returns `Result({}, String)`.

### `MakeDirectory`

Create a directory and every missing directory above it.
Relative paths use the same source-expression directory rules as the other file effects.

```eyg
match perform MakeDirectory("build/output") {
  Ok(_) -> { "ready" }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Making a directory that already exists succeeds. Returns `Result({}, String)`.

### `ReadDirectory`

List entries in a directory. Excludes `.` and `..`.

```eyg
match perform ReadDirectory(".") {
  Ok(entries) -> { entries }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Returns `Result(List({name: String, type: Directory({}) | File({size: Integer})}), String)`.

For a recursive walk, see
[`eyg_packages/fs/index.eyg`](../eyg_packages/fs/index.eyg)'s `list` and
`list_files` helpers.

### `CWD`

Return the Current Working Directory (CWD) where the `eyg` process was started.

```eyg
let cwd = perform CWD({})
```

Argument is unit (`{}`). Returns `Ok(String) | Error({})`.

## I/O

### `Now`

Returns the current wall-clock time as Unix epoch milliseconds.

```eyg
let millis = perform Now({})
```

Argument is unit (`{}`). Returns `Integer`.

### `StandardOut`

Write a string to stdout. No newline is added.

```eyg
perform StandardOut("hello\n")
```

Returns `{}`.

### `StandardError`

Write a string to stderr.

```eyg
perform StandardError("reading 3 files\n")
```

Returns `{}`.

### `StandardIn`

Read everything given to the program on standard input.
The bytes are read to the end rather than one line at a time.

```eyg
match perform StandardIn({}) {
  Ok(bytes) -> {
    match !string_from_binary(bytes) {
      Ok(text) -> { text }
      Error(_) -> { !never(perform Abort("input is not utf-8")) }
    }
  }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Argument is unit (`{}`). Returns `Ok(Binary) | Error(String)`.

### `Exit`

Stop the process immediately with an integer status.
A script's final integer value is already its status, this effect is for a program that exits early.

```eyg
perform Exit(1)
```

Nothing follows it, so its return type is `Never`.


### `Random`

Returns a uniformly random integer greater than or equal to 0 and less than max.

```eyg
let dice = !int_add(perform Random(6), 1)
```

Argument is `Integer` (the exclusive upper bound). Returns `Integer`.

### `Flip`

Returns a random boolean.

```eyg
match perform Flip({}) {
  True({}) -> { "heads" }
  False({}) -> { "tails" }
}
```

Argument is unit (`{}`). Returns `True({}) | False({})`.

### `Sleep`

Suspends the script for the given number of milliseconds.
Other effects in flight still progress.

```eyg
let _ = perform Sleep(1000)  // wait 1 second
```

Argument is `Integer` (milliseconds). Returns unit (`{}`).

### `Env`

Read a process environment variable.

```eyg
match perform Env("HOME") {
  Some(value) -> { value }
  None({}) -> { "" }
}
```

Argument is `String` (the variable name). Returns `Option(String)`.

### `Screen`

The Linux CLI can observe or operate an explicitly selected local X11
display. Build [eyg-screen](../packages/screen/README.md) and put it on
`PATH`, or set `EYG_SCREEN` to its absolute path. Set `EYG_SCREEN_DISPLAY`
to the local display number (for example `:1`). The CLI ignores an ambient
`DISPLAY` when selecting a screen. The [Browser library](../dark/browser)
also opens Chromium on that display when selected.

Both grants default to off. Enable each independently.

| Grant | EYG expression |
| --- | --- |
| `EYG_SCREEN_CAPTURE=1` | `perform Screen(Capture({}))` |
| `EYG_SCREEN_INPUT=1` | `perform Screen(Move({x: 80, y: 160}))` |
| `EYG_SCREEN_INPUT=1` | `perform Screen(Click({x: 80, y: 160}))` |
| `EYG_SCREEN_INPUT=1` | `perform Screen(Type("hello"))` |
| `EYG_SCREEN_INPUT=1` | `perform Screen(Press("Enter"))` |

All return `Result({width: Int, height: Int, content: Binary}, String)`.
Capture returns a PNG of the entire display (4 MiB limit). Input returns
zero dimensions and empty content. Coordinates count pixels from the top
left. Click uses the primary button. Type accepts 1–1024 printable ASCII
characters. Press accepts one printable character or a named key listed
in the helper README. Keyboard input goes to the focused window.

Use a disposable display for automation. A local display grant covers
**every application on that display**. These switches govern Screen only.
Direct CLI programs also have independent access to processes and files.
Run only trusted code.

### `WasiExec`

`perform WasiExec({module, arguments, directory, stdin})` runs a WASI
Preview 1 command in the direct CLI or a Cloud box. The `module` field holds the WebAssembly bytes as a `Binary`. The guest receives the mounted directory, string arguments and
binary stdin. The CLI performs each file operation before returning to
the guest. Completed changes survive a trap. Cloud checks each operation
as it happens and publishes approved changes on normal exit, including
nonzero exits. See [examples and permissions](wasi_exec.md).

### `SpawnWasm` and `SpawnWindow`

`perform SpawnWasm({module, arguments, directory})` starts a headless WASI
process on a private snapshot. Supply the same binary `module` as for `WasiExec`. Its file changes are discarded on exit.
Use the returned handle with `ProcessWrite`,
`ProcessRead` and `ProcessStop`. See [interactive commands](wasi_exec.md#interactive-commands).

`perform SpawnWindow({module, arguments, directory})` also lets the guest
draw in [one window](wasi_exec.md#guest-windows) and receive its local events.
Set `EYG_WINDOW=1` and select a local `EYG_SCREEN_DISPLAY`. Capture and
desktop input each require their own Screen grant.

### `Exec`

Run a program on the host and wait for it to finish.
The arguments are given to the program directly, there is no shell.

```eyg
match perform Exec({
  program: "gleam",
  arguments: ["test"],
  directory: ".",
  environment: []
}) {
  Ok({exit, output}) -> { exit }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

- `directory` is resolved like a file system path.
- `environment` overrides entries in the inherited environment.
- The program inherits the CLI's stdin. The CLI drains both output streams
  while the program runs, then returns stdout followed by stderr as UTF-8.
  The frame limit on `ProcessRead` does not apply to `Exec`.

Returns `Result({exit: Int, output: String}, String)`.
A program that runs returns `Ok`, `Error` means it could not be started.

### `Spawn`, `ProcessRead`, `ProcessWrite` and `ProcessStop`

Use these effects when you need to exchange messages while a program is
running. For instance, this script starts `cat`, sends one line, reads
its echo and stops it. Run this from the CLI using `eyg run`.

```eyg
let check = match {
  Ok(value) -> { value }
  Error(reason) -> { !never(perform Abort(reason)) }
}
handle Abort((reason, _) -> {
  let _ = perform StandardError(!string_append(reason, "\n"))
  !never(perform Exit(1))
}, (_) -> {
  let process = check(perform Spawn({
    program: "/bin/cat",
    arguments: [],
    directory: ".",
    environment: [],
    inherit_environment: False({}),
    pipes: []
  }))
  let _ = check(perform ProcessWrite({
    process, fd: 0, content: !string_to_binary("hello\n")
  }))
  let bytes = check(perform ProcessRead({
    process, fd: 1, until: 10, timeout: 2000, limit: 1024
  }))
  let _ = check(perform ProcessStop(process))
  match !string_from_binary(bytes) {
    Ok(text) -> { perform StandardOut(text) }
    Error(_) -> { perform StandardError("Expected UTF-8") }
  }
})
```

- `Spawn` uses the same program, argument and path rules as `Exec`. Set
  `inherit_environment` to `False({})` to supply only the given variables.
  `Ok(process)` holds an opaque string handle valid within the current run.
- By default EYG writes to stdin (0) and reads stdout (1) and stderr (2)
  separately. Use `pipes: [{fd: 3, read: False({})}, {fd: 4, read: True({})}]`
  to write to descriptor 3 and read from 4. Each extra descriptor from 3
  through 31 may be requested once.
- `ProcessWrite` sends the supplied binary bytes unchanged. Include any
  delimiters required by the child. On success it returns `Ok({})`.
- `ProcessRead` waits up to `timeout` milliseconds for the byte `until`.
  It returns `Ok(Binary)` excluding the delimiter and keeps any following
  bytes for the next call. An incomplete frame at EOF, timeout or a frame
  above `limit` bytes returns `Error(reason)`. Each pipe buffers up to
  8 MiB, including delimiters. Draining continues after overflow, but the
  reader then reports an error.
- `ProcessStop(process)` stops the child, invalidates the handle and returns
  `Ok({})`. On Unix the runtime terminates the entire child process group.
  An invalid handle or pipe direction returns `Error(reason)`.

### `TemporaryDirectory` and `DiscardTemporaryDirectory`

`perform TemporaryDirectory({})` creates a private directory and returns
`Ok(path)` or `Error(reason)`. `perform DiscardTemporaryDirectory(path)`
removes that directory and its contents immediately. The runtime accepts
only paths it created in this run.

The CLI owns spawned processes and temporary directories until the run
finishes. It stops remaining children before removing their directories,
including on a handled interrupt, an execution failure or `Exit`. These
effects run with your user permissions. They are available to local scripts
and excluded from the default agent and Cloud box harnesses.

## Network

### `Fetch`

Make an HTTP request.

```eyg
let request = {
  method: GET({}),
  scheme: HTTP({}),
  host: "example.com",
  port: None({}),
  path: "",
  query: None({}),
  headers: [],
  body: !string_to_binary("")
}
match perform Fetch(request) {
  Ok({status, headers, body}) -> { status }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Returns `Result({status: Int, headers: List(...), body: Binary}, String)`.

## Parsing

### `DecodeJSON`

Parse a JSON binary into a flat list of `{term, depth}` events.

```eyg
match perform DecodeJSON(!string_to_binary("{\"x\": 1}")) {
  Ok(events) -> { events }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Each event's `term` is one of: `True | False | Null | Integer i | String s | Number {sign, integer, decimal, exponent} | Array | Object | Field name`.

`Number` holds any number with a fraction or exponent, `-23.05e1` is `Number({sign: Negative({}), integer: 23, decimal: {numerator: 5, size: 2}, exponent: 1})`.

### `EYGParse`

Parse EYG source text into the canonical flat AST representation.

```eyg
match perform EYGParse("let x = 1\nx") {
  Ok(nodes) -> { nodes }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Argument is `String`. Returns `Ok(List(AstNode)) | Error(String)`.
AST nodes appear in pre-order and their fixed-arity children follow them in the
list. The CLI accepts both text syntax and DAG JSON through this effect.

## Cryptography

### `Hash`

Compute a cryptographic digest of a binary.

```eyg
let digest = perform Hash({algorithm: SHA256({}), bytes: !string_to_binary("abc")})
```

| Field | Type | Notes |
|---|---|---|
| `algorithm` | `SHA256({})` | The hash algorithm to use |
| `bytes` | `Binary` | The data to hash |

Returns `Binary` (the raw digest).

### `CreateKey`

Generate a key pair for a named algorithm.

```eyg
let key = match perform CreateKey(Eddsa({})) {
  Ok(key) -> { key }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

The request is an open algorithm variant. Currently the CLI supports
`Eddsa({})`, which generates an Ed25519 key and returns
`Ok(Eddsa({kty: "OKP", crv: "Ed25519", x, d}))`; `x` is the raw public key and
`d` is the raw private seed as binaries.

### `Sign`

Sign a binary with key material in the shape returned by `CreateKey`.

```eyg
match perform Sign({key: key, data: !string_to_binary("message")}) {
  Ok(signature) -> { signature }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

Returns `Result(Binary, String)`. The signature is the raw Ed25519 signature
binary; invalid key material is returned as `Error(reason)` rather than
crashing the host runtime.
