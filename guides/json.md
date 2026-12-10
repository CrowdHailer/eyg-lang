---
name: json
description: Encode, decode and parse JSON strings with EYG.
updated: 2026-12-10
group: Language
order: 120
---

# JSON

EYG is a strongly typed language.
When decoding JSON it MUST also be passed into a useful datastructure.
The `@json` package is for decoding and encoding JSON.

This guide is exercise-first: read a section, run the examples, then do the
exercise and check your answer. `parse` performs the `DecodeJSON` effect, so
run the parsing snippets with `eyg run -c '<code>'` (they fail under
`eyg eval`). The `encode` examples are pure and run under `eyg eval -c`.

## Parsing simple values

```eyg
let {parse: parse, decode: decode} = @json
let result = parse("true", decode.boolean)
// Will return Ok(True({}))
let result = parse("3", decode.integer)
// Will return Ok(3)
let result = parse("\"hi\"", decode.string)
// Will return Ok("hi")
```

EYG does not support parsing floats.

**Exercise.** Predict, then verify with `eyg run -c`: what does
`parse("false", decode.boolean)` return?

**Answer.** `Ok(False({}))`.

## Parsing lists

```eyg
let {parse: parse, decode: decode} = @json
let decoder = decode.list(decode.integer)
let result = parse("[1, 2, 3]", decoder)
// Will return Ok([1, 2, 3])
```

**Exercise.** Decode `["a", "b"]` with `decode.list(decode.string)`.

**Answer.** `Ok(["a", "b"])`.

## Parsing objects

```eyg
let {parse: parse, decode: decode} = @json
let decoder = decode.object((decoded) -> {
  let foo = decode.field("foo", decode.integer, decoded)
  {foo: foo}
})
parse("{\"foo\": 3}", decoder)
// will return Ok({foo: 3})
```

**Exercise.** Decode `{"name": "Ada", "age": 36}` into `{name, age}` with
two `decode.field` calls.

**Answer.**

```eyg
let decoder = decode.object((decoded) -> {
  let name = decode.field("name", decode.string, decoded)
  let age = decode.field("age", decode.integer, decoded)
  {name: name, age: age}
})
// parse("{\"name\": \"Ada\", \"age\": 36}", decoder)
// → Ok({name: "Ada", age: 36})
```

## Handling errors

The json library returns string errors. The message describes what was
expected:

```eyg
let {parse: parse, decode: decode} = @json
let result = parse("[]", decode.boolean)
// Will return Error("Expected boolean")
```

**Exercise.** What does `parse("3", decode.string)` return?

**Answer.** `Error("Expected string")` — a JSON number is not a string.

## Encoding

`encode` builds a JSON string from EYG values.
Each encoder returns a `String`, compose them for nested documents.
This example is pure — run it with `eyg eval -c`.

```eyg
let {encode} = @json
encode.object([
  encode.field("name", encode.string("Ada")),
  encode.field("tags", encode.array([encode.string("admin")])),
  encode.field("age", encode.integer(36)),
  encode.field("active", encode.boolean(True({}))),
  encode.field("manager", encode.null({}))
])
// will return "{\"name\":\"Ada\",\"tags\":[\"admin\"],\"age\":36,\"active\":true,\"manager\":null}"
```

## Checking your work with aok

Turn the exercises into a test file so `eyg` tells you when you are right.
Save this as `exercise.eyg` and run `eyg run exercise.eyg` — it prints
`3 passed, 0 failed` when every answer above is correct:

```eyg
let {assert} = @aok
let {parse: parse, decode: decode} = @json

let tests = [
  {name: "decode false", test: (_) -> {
    let _ = assert.equal(parse("false", decode.boolean), Ok(False({})))
    {}
  }},
  {name: "decode a list of strings", test: (_) -> {
    let _ = assert.equal(parse("[\"a\", \"b\"]", decode.list(decode.string)), Ok(["a", "b"]))
    {}
  }},
  {name: "an array is not a boolean", test: (_) -> {
    let result = parse("[]", decode.boolean)
    let _ = assert.equal(result, Error("Expected boolean"))
    {}
  }}
]

@aok.all(tests)
```

Extend the list with your own exercises; see
[writing tests with aok](/guides/writing-tests-with-aok) for assertions and effect
expectations.

## Where next

- [locate me](/guides/locate-me) — a worked example decoding a real API response.
- [writing tests with aok](/guides/writing-tests-with-aok) — assertions and ordered
  effect expectations.
- [CLI effects reference](/guides/cli-effects-reference) — the raw `DecodeJSON`
  effect these helpers wrap.