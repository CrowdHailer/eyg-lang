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
- `environment` is merged with existing environment

Returns `Result({exit: Int, output: String}, String)`.
A program that runs returns `Ok`, `Error` means it could not be started.

### `WasiCall`

Run a WebAssembly (WASI Preview 1) command as a pure function.

```eyg
match perform WasiCall({module, arguments: ["format", "--stdin"], stdin: !string_to_binary(source)}) {
  Ok({exit, stdout, stderr}) -> { !string_from_binary(stdout) }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

- `module` is the bytes of a WebAssembly module, for example from `ReadFile`.
- `arguments` do not include the name of the program.

Returns `Result({exit: Int, stdout: Binary, stderr: Binary}, String)`.
A command that runs returns `Ok`, `Error` means the module is not a valid command or that it trapped.

The command has no files, network or environment variables. The time is always zero and random bytes are always the same.
There is no time limit, a command that does not finish blocks the program.
See the [Gleam CLI](../packages/wasm_gleam_compiler/README.md) for a complete example.

### `WasiExec`

Run a WebAssembly (WASI Preview 1) command with access to a directory.

```eyg
match perform WasiExec({module, arguments: ["build"], directory: ".", stdin: !string_to_binary("")}) {
  Ok({exit, stdout, stderr}) -> { exit }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

- `directory` is resolved like a file system path. The command sees it as `/`.
- The other fields and the return value are the same as `WasiCall`.

The command works on the real files, so changes remain when it fails.
It can read and write everything in the directory, including secrets, and nothing outside of it.
It cannot follow symbolic links that are absolute or leave the directory, and cannot make symbolic links.
The time and random bytes are real. There is no network and there are no environment variables.
There is no time limit, a command that does not finish blocks the program.

Prefer `WasiCall` for commands that only need stdin and stdout.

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
