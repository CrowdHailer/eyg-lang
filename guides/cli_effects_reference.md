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

### `StartInteractive`

Wait for several independent operations while keeping one owner of the state.
`StandardIn` reads until EOF and a normal `Fetch` suspends the entire caller.
Neither can wake the same program on input **or** completion without losing the other wait.
The JavaScript CLI provides this scoped effect in `run`, `script`, `shell` and `tui`.
It is separate from the policy-controlled computer harness. `eval` stays pure.

```eyg
let key = {id: "key", run: (_) -> { Key(perform NextKey({})) }}
let size = {id: "size", run: (_) -> { Size(perform NextResize({})) }}
let tasks = [key, size]
let update = (state, action) -> {
  match action {
    Size(s) -> {
      let _ = perform Draw(["Press q to return", !int_to_string(s.columns)])
      {state: s.columns, tasks}
    }
    Key(k) -> {
      match !equal(k, "q") {
        True(_) -> { {state, tasks: []} }
        False(_) -> { {state, tasks} }
      }
    }
  }
}
perform StartInteractive({state: 0, tasks, update})
```

`Task(A) = {id: String, run: ({}) -> A}`. `update: (S, A) -> {state: S, tasks: List(Task(A))}`.
The same `S` and `A` occur throughout the effect signature. As with other EYG effects,
calls sharing a single effect row must agree on these types. `eyg check` a call to a
script's entry point to check against the CLI harness, rather than just inferring its function type.

- The caller suspends. An empty list, including at entry, returns `Ok(final_state)`.
  Each nonempty list is the **whole desired set**, not additional commands.
- New IDs start once. Keep an ID to preserve a pending or queued invocation, even if
  its closure has changed. On delivery the slot becomes available: re-list it to
  run the latest thunk again. Use a fresh ID for a replacement that must start now.
- Removing an ID invalidates even queued results, clears waits and requests HTTP abort.
  This cannot undo remote work or a file read already in progress. No cancelled
  continuation may resume application code. IDs are local to this call.
- Updates run one at a time in readiness order. There is no preemption or hard timing
  guarantee. Use short computations. A task can perform multiple waits in sequence.
- Task thunks can use `NextKey({})` (string, e.g. `"j"`, `"up"`), `NextResize({})`
  (current `{columns, rows}`, then changed sizes per slot), `ReadFile`, `Fetch` and
  `Sleep`. Terminal input is broadcast to key slots; each retains up to 256 extra keys,
  dropping overflow. Resize reports the latest dimensions. Only `update` may `Draw(lines)`:
  replace the screen with plain strings, stripping control characters and clipping to the terminal.
  Import dependencies before starting; callbacks run with their captured values, their own
  local handlers and these scoped host effects. A surrounding handler can intercept
  `StartInteractive` itself, not the operations inside host-run callbacks.
- Without terminal effects, e.g. two HTTP requests, no TTY is needed. `Ctrl+C` or `Ctrl+Q`
  in a captured terminal, EOF, invalid plans (including duplicate IDs), callback errors or
  an unavailable terminal end the session with `Error(String)`. Normal `Fetch`/`ReadFile`
  failures remain data in the task. Terminal settings are restored before the caller resumes.

See [the presentation](interactive.html) and [ten runnable viewers](../examples/interactive/README.md).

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

### `TerminalFrame`

In the structural shell (`eyg tui`), show a full screen of plain text and
wait for one terminal event. `StandardIn` asks for a complete input and
`StandardOut` records output in shell history. A picker, editor or other
interactive view needs to replace its previous screen and react to individual
keys. `TerminalFrame` does both using the shell's existing terminal event loop.

```eyg
let next = !fix((self, text) -> {
  match perform TerminalFrame([text, "Press q to finish."]) {
    Key(key) -> {
      match !equal(key, "q") {
        True(_) -> { text }
        False(_) -> { self(key) }
      }
    }
    Paste(pasted) -> { self(pasted) }
    Resize(_) -> { self(text) }
  }
})
next("Press a key")
```

The argument is a `List(String)`, one row per string, clipped to the screen.
The reply is `Key(String)` (for example `"a"`, `"up"` or `"enter"`),
`Paste(String)` or `Resize({width: Integer, height: Integer})` in terminal cells.
Each call waits for a new event. Return a value to finish the interaction and
continue the calling expression. Esc cancels the whole evaluation; Ctrl+Q quits
the CLI. The shell omits frames and their replies from effect history.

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
