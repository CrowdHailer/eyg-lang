---
name: Error index
description: Every corpus error with its program and message.
group: Tooling
order: 290
---

# Error index

GENERATED from the error corpus pins — do not edit by hand.
Regenerate: `eyg run spec/error_corpus/generate_index.eyg`

Every entry is a real failing EYG program and the message it produces.
The corpus is the test fixture that keeps messages honest.

A letter a or b after an id means one defect pinned under two
commands, so `C7a` is C7's program run through the `run` command.
A `.run` suffix means the same input pinned through a second command,
so `D1.run` is D1's input driven by `run`.

An entry can repeat under a descriptive heading. That repetition is the
pin's own title, kept as a second index into it.

## A1 — `eval`

```eyg
let x 5
```

> error: expected `=` after let binding name at position 6
> hint: let bindings use the form `let name = expression`, names are lower snake\_case such as `star_count`

## A2 — `eval`

```eyg
5 + 3
```

> error: unexpected `+` at position 2 — the expression is complete but there are leftover tokens
> hint: EYG uses function calls for operations (e.g. !int\_add(a, b)), not infix operators

## A3 — `eval`

```eyg
[1, 2
```

> error: unclosed list — expected `]` to close the `[` opened at position 0
> hint: every `[` must be closed with a `]`

## A4 — `eval`

```eyg
{a: 1
```

> error: unclosed record — expected `}` to close the `{` opened at position 0
> hint: every `{` must be closed with a `}`

## A5 — `eval`

```eyg
"hello world
```

> error: unterminated string literal at position 0
> hint: close the string with a double-quote `"`

## A6 — `eval`

```eyg
perform log
```

> error: expected an uppercase effect name after `perform` at position 8
> hint: effect names must start with an uppercase letter, e.g. `perform Log`

## A7 — `eval`

```eyg
perfom log
```

> error: `perfom` at position 0 — did you mean `perform`?
> hint: keywords start a call, e.g. `perform Log("x")`; a bare name reads as an expression

## A8 — `eval`

```eyg
let f = () -> { 1 } f(1)
```

> error: expected a name or `{` to destructure, found `)` at position 9
> hint: view the syntax guide at https://eyg.run/guides/eyg-syntax-guide

## A9 — `eval`

```eyg
let x = "café"  let y 5
```

> error: expected `=` after let binding name at position 23
> hint: let bindings use the form `let name = expression`, names are lower snake\_case such as `star_count`

## B1 — `check`

```eyg
missing_thing
```

> error: missing variable 'missing\_thing'
> hint: check 'missing\_thing' is defined

## B2 — `check`

```eyg
todo
```

> error: code incomplete
> hint: this expression is not yet implemented

## B3 — `check`

```eyg
let n = 1 !int_add(n, "str")
```

> error: type mismatch: Integer required, String supplied
> hint: the value at the caret is not the type this position needs

## B4 — `check`

```eyg
perform Log("x")
```

> error: unhandled effect 'Log'
> hint: handle this effect or run the program in a runtime that supports it

## B5 — `check`

```eyg
let a = missing_x  let b = missing_y  a
```

> error: missing variable 'missing\_x'
> hint: check 'missing\_x' is defined
> error: missing variable 'missing\_y'
> hint: check 'missing\_y' is defined

## B6 — `check`

```eyg
import "./nope.eyg"
```

> error: missing reference ./nope.eyg
> hint: the referenced module is not available

## C1 — `run`

```eyg
match 5 {}
```

> error: no cases matched for: 5
> hint: add a matching case branch or an otherwise branch for this tag

## C2 — `run`

```eyg
1(2)
```

> error: function expected got: 1
> hint: only functions, builtins, and partially applied operations can be called

## C3 — `run`

```eyg
{}.nope
```

> error: record {} has no field: nope
> hint: check the record contains this field before selecting or overwriting it

## C4 — `run`

```eyg
perform Log("x")
```

> error: unhandled effect Log("x")
> hint: handle this effect or run the program in a runtime that supports it

## C5 — `run`

```eyg
!int_multiply(4503599627370496, 2)
```

> error: integer out of range
> hint: on the JavaScript target integers must be within the safe range (-(2^53-1) to 2^53-1)

## C6 — `run`

```eyg
let lib = import "./lib.eyg"
let go = (x) -> {
  lib(1)
}
go(1)
```

> error: no cases matched for: 1
> hint: add a matching case branch or an otherwise branch for this tag

## D2 — `run`

```eyg
{"0":"a","f":{"0":"p","l":"Log"},"a":{"0":"a","f":{"0":"b","l":"int_add"},"a":{"0":"i","v":1}}}
```

> error: unhandled effect Log(!int\_add(1))
> hint: handle this effect or run the program in a runtime that supports it

## D3 — `run`

```eyg
{"0":".","i":"./missing.eyg.json"}
```

> error: the program could not load a module it depends on
> hint: check that the module exists and the import path is correct

## D4 — `run`

```eyg
{"0":"a","f":{"0":"p","l":"Log"},"a":{"0":"s","v":"x"}}
```

> error: unhandled effect 'Log'
> hint: handle this effect or run the program in a runtime that supports it

## E1 — `run`

```eyg
match 5 {}
```

> error: this match has no branch
> hint: add a branch, e.g. `match x { Ok(a) -> { a } }`

## E2 — `run`

```eyg
let boom = (x) -> { perform NoSuchEffect(x) } boom(1)
```

> error: NoSuchEffect is not an effect this runtime compiles
> hint: compiled code has no host: the effects it can perform are Alert, Log - run this program with `eyg run` to use the effects your runtime has

## G1 — `run`

```eyg
let x = "ééééé"
let y = 1
u
```

> error: variable undefined: u
> hint: check the variable name or add a `let` binding before it is used

## G2 — `run`

```eyg
let x = "😀😀"
u
```

> error: variable undefined: u
> hint: check the variable name or add a `let` binding before it is used

## G3 — `run`

```eyg
let x = "👋👋→→→→"

let c = 1

unused_value
```

> error: variable undefined: unused\_value
> hint: check the variable name or add a `let` binding before it is used

## G4 — `run`

```eyg
let a = [1, 2
let b = {x: 1
a
```

> error: unexpected `let` at position 14; still open: the list opened at position 8
> hint: view the syntax guide at https://eyg.run/guides/eyg-syntax-guide

## A10 — `eval`

```eyg
{"a": 1}
```

> error: unexpected `"a"` at position 1; still open: the record opened at position 0
> hint: view the syntax guide at https://eyg.run/guides/eyg-syntax-guide; this input also reads as IR JSON, but it has no `0` field

## A11 — `eval`

```eyg
import "./lib.eyg"
let go = (x) -> {
  x
}
go(1)
```

> error: the import `./lib.eyg` at position 0 completed the block - `let` cannot follow an expression
> hint: bind the import: `let lib = import "./lib.eyg"` - the lets that follow chain into one expression

## C7a — `run`

```eyg
!int_add(1)(2)
```

> info: the program produced nothing
> hint: the program performed no effect, so it had nothing to show - print a value with perform StandardOut, or perform another effect

## D1.run — `run`

```eyg
{"0":"a","f":{"0":"p","l":"Log"},"a":{"0":"s","v":"x"}}
```

> error: unhandled effect Log("x")
> hint: handle this effect or run the program in a runtime that supports it

## G1 inline origin — `run`

```eyg
let x = "ééééé"
let y = 1
u
```

> error: variable undefined: u
> hint: check the variable name or add a `let` binding before it is used

## C2 not a function — `run`

```eyg
1(2)
```

> error: function expected got: 1
> hint: only functions, builtins, and partially applied operations can be called

## C1 no case matched — `run`

```eyg
match 5 {}
```

> error: no cases matched for: 5
> hint: add a matching case branch or an otherwise branch for this tag

## C4 unhandled effect — `run`

```eyg
perform Log("x")
```

> error: unhandled effect Log("x")
> hint: handle this effect or run the program in a runtime that supports it

## C3 missing record field — `run`

```eyg
{}.nope
```

> error: record {} has no field: nope
> hint: check the record contains this field before selecting or overwriting it

## C5 integer out of range — `run`

```eyg
!int_multiply(4503599627370496, 2)
```

> error: integer out of range
> hint: on the JavaScript target integers must be within the safe range (-(2^53-1) to 2^53-1)

## G1 frame and excerpt agree — `run`

```eyg
let x = "ééééé"
let y = 1
u
```

> error: variable undefined: u
> hint: check the variable name or add a `let` binding before it is used

## C7a silent partial application — `run`

```eyg
!int_add(1)(2)
```


## G2 four byte frame and excerpt agree — `run`

```eyg
let x = "😀😀"
u
```

> error: variable undefined: u
> hint: check the variable name or add a `let` binding before it is used

## G3 heavy multibyte frame and excerpt agree — `run`

```eyg
let x = "👋👋→→→→"

let c = 1

unused_value
```

> error: variable undefined: unused\_value
> hint: check the variable name or add a `let` binding before it is used
