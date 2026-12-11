---
name: CLI effects reference
description: Reference for effects implemented by the eyg CLI .
group: Effects
order: 200
---

EYG separates the **declaration** of an effect (in your script:
`perform Foo(...)`) from its **implementation** (provided by the runner).
The CLI in this repository ([`packages/gleam_cli`](https://github.com/CrowdHailer/eyg-lang/tree/main/packages/gleam_cli))
implements the effects below.

The examples on this page perform effects, which you can verify with
`eyg run -c '<code>'` because `eyg eval` does not run effects. The `Abort`
effect is handled by the runtime instead of being listed below, so a snippet
that performs `Abort` passes `eyg run` but not `eyg check`.

## File system

A relative filesystem path is resolved from the directory of the source
expression that performs the effect. Inline code, code from stdin, and the
REPL have no source directory, so their relative paths resolve from the
current working directory instead. Shared and published modules have no
source directory either, so a relative path from them always fails. If you
want to read relative to where a script runs, use `perform CWD({})` to build
an absolute path.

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
| `path` | `String` | Absolute, or relative to the source expression's directory |
| `offset` | `Int` | Byte offset to start reading from |
| `limit` | `Int` | Maximum bytes to read |

Returns `Result(Binary, String)`.

### `WriteFile`

Overwrite a file with new contents (creating it if necessary).

```eyg
perform WriteFile({path: "out.txt", contents: !string_to_binary("hello")})
```

Returns `Result({}, String)`.

### `DeleteFile`

Delete a file at the given path. Deleting a file that does not exist is
an error, and it comes back through the `Result` return type. If you want
delete to be idempotent, match `Error(_)` and ignore it.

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

Create a directory and every missing directory above it. Relative paths
follow the same source-expression directory rules as the other file
effects.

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

Returns `Result(List({name: String, type: Directory({}) | File({size: Int})}), String)`.

For a recursive walk, see the `list` and `list_files` helpers in
[`eyg_packages/fs/index.eyg`](https://github.com/CrowdHailer/eyg-lang/blob/main/eyg_packages/fs/index.eyg).

### `CWD`

Return the current working directory (CWD) where the `eyg` process was
started.

```eyg
let cwd = perform CWD({})
```

The argument is unit (`{}`). It returns `Ok(String) | Error({})`.

## I/O

### `Now`

Return the current wall-clock time as Unix epoch milliseconds.

```eyg
let millis = perform Now({})
```

The argument is unit (`{}`). It returns an `Int`.

### `StandardOut`

Write a string to stdout. It does not add a newline.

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

Read everything given to the program on standard input. The bytes are read
to the end rather than one line at a time.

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

The argument is unit (`{}`). It returns `Ok(Binary) | Error(String)`.

### `Exit`

Stop the process immediately with an integer status. A script's final
integer value is already its status, so this effect is for a program that
exits early.

```eyg
perform Exit(1)
```

Nothing follows it, so its return type is `Never`.


### `Random`

Returns a uniformly random integer greater than or equal to 0 and less than max.

```eyg
let dice = !int_add(perform Random(6), 1)
```

The argument is an `Int` that acts as the exclusive upper bound. It
returns an `Int`.

### `Flip`

Returns a random boolean.

```eyg
match perform Flip({}) {
  True({}) -> { "heads" }
  False({}) -> { "tails" }
}
```

The argument is unit (`{}`). It returns `True({}) | False({})`.

### `Sleep`

Suspend the script for the given number of milliseconds. Other effects in
flight still progress.

```eyg
let _ = perform Sleep(1000)  // wait 1 second
```

The argument is an `Int` number of milliseconds. It returns unit (`{}`).

### `Env`

Read a process environment variable.

```eyg
match perform Env("HOME") {
  Some(value) -> { value }
  None({}) -> { "" }
}
```

The argument is a `String` naming the variable. It returns
`Option(String)`.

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

`Number` holds any number with a fraction or exponent. For example,
`-23.05e1` is `Number({sign: Negative({}), integer: 23, decimal: {numerator: 5, size: 2}, exponent: 1})`.

### `EYGParse`

Parse EYG source text into the canonical flat AST representation.

```eyg
match perform EYGParse("let x = 1\nx") {
  Ok(nodes) -> { nodes }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

The argument is a `String`. It returns `Ok(List(AstNode)) | Error(String)`.
AST nodes appear in pre-order, and their fixed-arity children follow them in
the list. The CLI accepts both text syntax and DAG JSON through this
effect.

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
`Ok(Eddsa({kty: "OKP", crv: "Ed25519", x, d}))`. The `x` field is the raw
public key and the `d` field is the raw private seed, both as binaries.

### `Sign`

Sign a binary with key material in the shape returned by `CreateKey`.

```eyg
match perform Sign({key: key, data: !string_to_binary("message")}) {
  Ok(signature) -> { signature }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

It returns `Result(Binary, String)`. The signature is the raw Ed25519
signature binary. Invalid key material comes back as `Error(reason)` rather
than crashing the host runtime.

## Authenticated services

The CLI has no authenticated-service effects, so `perform GitHub(...)`,
`perform DNSimple(...)` and similar fail with `unhandled effect`.

The eyg.run web runtime is different. It provides OAuth-managed service
effects through [spotless](https://hex.pm/packages/spotless). The first use
performs the OAuth flow and caches the token, and the request is rewritten
to the service's API host with the bearer token attached. The web runtime
supports `DNSimple`, `GitHub` and `Vimeo`. See the
[integration guides](/guides/github) for each service.

From the CLI, call a service API directly with `Fetch` and supply the token
yourself. For example, you can read it from the environment:

```eyg
let token = match perform Env("GITHUB_TOKEN") {
  Some(token) -> { token }
  None({}) -> { !never(perform Abort("GITHUB_TOKEN is not set")) }
}
let request = {
  method: GET({}),
  scheme: HTTPS({}),
  host: "api.github.com",
  port: None({}),
  path: "/user",
  query: None({}),
  headers: [{key: "authorization", value: !string_append("Bearer ", token)}],
  body: !string_to_binary("")
}
match perform Fetch(request) {
  Ok({status, body}) -> { status }
  Error(reason) -> { !never(perform Abort(reason)) }
}
```

## Where next

- [builtins reference](/guides/builtins-reference) — pure runtime functions.
- [advanced effects](/guides/advanced-effects) — handling effects in your programs.
- [writing scripts](/guides/writing-scripts) — packaging effects into scripts.
