//// Each test is a mistake that models make and the part of the message that corrects it.

import eyg/sdk
import gleam/list
import gleam/string
import loam/sandbox

fn run(code) {
  let handler = fn(label, input, _location, state) {
    sdk.unhandled(label, input, state)
  }
  let work = sdk.check_and_run(sdk.new("/project"), code, handler, Nil)
  let assert #(sandbox.Returned(#(result, _, _)), _) =
    sandbox.run(work, sandbox.sandbox())
  let assert Error(sdk.Failure(message:, ..)) = result
  message
}

/// Every part is in the message.
fn says(code, parts) {
  let message = run(code)
  list.each(parts, fn(part) {
    case string.contains(message, part) {
      True -> Nil
      False -> panic as { "no `" <> part <> "` in\n" <> message }
    }
  })
}

pub fn recursion_test() {
  "let count = (n, acc) -> { count(n, acc) }\ncount(1, 2)"
  |> says([
    "`let count = !fix((count, n, acc) -> { ... })`",
    "calls itself here",
  ])
}

pub fn names_test() {
  says("!int_mul(1, 2)", ["write `!int_multiply`"])
  says("!int_lt(1, 2)", ["match !int_compare(a, b)", "`Lt(_)`"])
  says("!string_apend(\"a\", \"b\")", ["write `!string_append`"])
  says("!binary_slice(1)", ["!binary_size(Binary) -> Integer", "!int_add"])
  says("let total = 1\ntotl", ["write `total`"])
  says("let f = (a) -> { a }\n!f(1)", ["write `f`"])
  says("int_add(1, 2)", ["write `!int_add`"])
  says("!int_mod(1, 2)", ["let modulo = (a, b) -> {"])
  says("Ok(_)", ["write `{}`"])
  says("something", ["give `something` a value"])
  says("match !int_compare(1, 2) { Less(_) -> { 1 } More(_) -> { 2 } }", [
    "this can be `Lt`, `Eq` and `Gt`",
  ])
}

pub fn scope_test() {
  says("let a = (x) -> { b(x) }\nlet b = (x) -> { x }\na(1)", [
    "`b` is not defined yet", "move this above",
  ])
  says("let a = (x) -> {\n  let y = x\n  y\n}\ny", ["`y` does not exist here"])
}

pub fn record_test() {
  says(
    "match !list_pop([1]) { Ok({first, rest}) -> { first } Error(_) -> { 0 } }",
    ["write `{head: first, tail: rest}`"],
  )
  says("let p = {name: \"a\"}\np.age", ["the fields are `name`"])
  says("let list = {map: (x) -> { x }}\nlist.sort([1])", ["let sort = ("])
  says("let p = {name: \"a\"}\n{age: 1, ..p}", ["a new record with all"])
  says("let {head, tail} = !list_pop([1])\nhead", [
    "match !list_pop([1]) {\n    Ok({head, tail}) -> { ... }\n    Error(_) -> { ... }",
  ])
  says("let {head} = [1]\nhead", ["!list_pop"])
  says("let {a} = (_) -> { {a: 1} }\na", ["call it first"])
}

pub fn match_test() {
  says("match !int_compare(1, 2) { Lt(_) -> { 1 } Eq(_) -> { 2 } }", [
    "add `Gt(_) -> { ... }`",
  ])
  says(
    "match !int_compare(1, 2) { Lt(_) -> { 1 } Eq(_) -> { 2 } Lt(_) -> { 3 } }",
    ["one branch for each tag", "write `Gt`"],
  )
  says("match !list_pop([1]) { Cons(_) -> { 1 } | (_) -> { 2 } }", [
    "the tags are `Ok` and `Error`",
  ])
  says("match !equal(1, 2) { True(_) -> { 1 } False(_) -> { \"a\" } }", [
    "return the same type", "`Integer`", "`String`",
  ])
  says(
    "match !string_from_binary(!string_to_binary(\"\")) { Ok(a) -> { a } Error(reason) -> { reason } }",
    ["`reason` is `{}` and from the other branches it is `String`"],
  )
  says("match 5 { True(_) -> { 1 } | (_) -> { 2 } }", ["match !int_compare(5"])
  says("match [1] { Ok(_) -> { 1 } | (_) -> { 2 } }", ["match !list_pop([1])"])
  says("let r = {a: 1}\nmatch r { Ok(_) -> { 1 } | (_) -> { 2 } }", [
    "let {a} = r",
  ])
  says("match !int_divide(1, 2) { Ok({n}) -> { n } Error(_) -> { 0 } }", [
    "`Ok` is `Integer` and this branch uses it as `{n: Integer, ..}`",
  ])
}

pub fn call_test() {
  says("!int_add(1, \"2\")", ["`!int_add` needs `Integer`", "!int_parse"])
  says("!string_append(\"a\", 5)", ["write `!int_to_string(5)`"])
  says("!int_add(1, !int_divide(4, 2))", [
    "match !int_divide(4, 2) {\n    Ok(value) -> { ... }\n    Error(_) -> { ... }",
  ])
  says("!int_add(1, 2, 3)", ["remove this, `!int_add` takes 2 arguments"])
  says("let f = (a, b) -> { a }\n!int_add(f(1), 2)", [
    "`f` takes 2 arguments and this has 1",
  ])
  says("!list_fold((a, b) -> { a }, [1], 2)", ["in another order"])
  says("!list_fold([1], 0, [2])", ["`!list_fold` needs"])
  says("!list_fold([1], \"\", (text, n) -> { !string_append(text, \"\") })", [
    "the parameters are in another order", "`(Integer, String)`",
  ])
  says("let x = 1\nx(2)", ["only a function can be called"])
  says("Ok(1, 2)", ["a tag has one value"])
  says("!never(1)", ["!never(perform Exit(1))"])
}

pub fn list_test() {
  says("[1, \"a\"]", ["all items of a list", "`Integer`", "`String`"])
  says("[1, ..!string_split(\"a\", \"\")]", ["`..` takes a list", "`.tail`"])
}

pub fn effect_test() {
  says("perform Launch(1)", ["`Launch`", "the effects are", "`ReadFile`"])
  says("perform ReadFile(\"a\")", ["`ReadFile` needs `{path: String"])
  says("match ReadFile(\"a\") { Ok(_) -> { 1 } Error(_) -> { 2 } }", [
    "write `perform ReadFile`",
  ])
}

/// The type of the matched value is right, so the mistake is in what the branches do.
pub fn inside_branches_test() {
  let program = fn(ok, error) {
    "let result = perform ReadFile({path: \"a\", offset: 0, limit: 1})
match result {
  Ok(bytes) -> { " <> ok <> " }
  Error(reason) -> { " <> error <> " }
}"
  }
  says(program("\"a\"", "perform Exit(1)"), [
    "write `!never(perform Exit(...))`",
  ])
  says(
    program(
      "let _ = perform WriteFile({path: \"a\", contents: \"b\"})\n\"a\"",
      "reason",
    ),
    ["`contents` is `String`", "write `!string_to_binary(\"b\")`"],
  )
  says(program("\"a\"", "!string_length(reason)"), [
    "all branches of a `match` return the same type", "`Integer`",
  ])
}

pub fn effect_in_function_test() {
  "let read = (path) -> { perform ReadFile({path, offset: \"0\", limit: 1}) }
match read(\"a\") { Ok(_) -> { 1 } Error(_) -> { 2 } }"
  |> says(["`offset` is `String`, `ReadFile` needs `Integer`"])
  "let read = (_) -> {
  match perform ReadFile({path: \"a\", offset: 0, limit: 1}) {
    Ok(text) -> { !string_append(text, \"\") }
    Error(_) -> { \"\" }
  }
}
read({})"
  |> says(["`Ok` is used as `String`, `ReadFile` returns `Binary`"])
}

pub fn function_argument_test() {
  "!list_fold([\"a\"], 0, (n, total) -> { !int_add(n, total) })"
  |> says(["argument 1 is used as `Integer`, `!list_fold` gives it `String`"])
  "let f = !fix((f, n) -> { !int_add(n, f(\"a\")) })\nf(1)"
  |> says(["a recursive function calls itself with another type"])
}

pub fn recursive_type_test() {
  says("let f = (f, n) -> { f(f, n) }\nf(f, 1)", ["remove the argument"])
  says("!fix((build, n) -> { Node(build(n)) })", ["there are no trees"])
  says("!list_fold([1], [], (acc, n) -> { [n, ..acc] })", [
    "`(Integer, List(a))`",
  ])
}

/// The names of type variables are the same as in the documentation.
pub fn types_are_short_test() {
  let message = run("!list_fold(1, 2, 3)")
  assert string.contains(message, "(List(a), b, (a, b) -> b) -> b")
  assert !string.contains(message, "<")
}

/// The mistakes in the syntax do not hide the other ones.
pub fn types_after_syntax_test() {
  says("let n = !int_mul(2, 3);\nn", [
    "nothing separates bindings", "write `!int_multiply`",
  ])
}

pub fn imported_errors_are_kept_test() {
  let work =
    sdk.check(sdk.new("/project"), {
      let assert Ok(program) =
        sdk.parse("let a = import \"./a.eyg\"\n!int_add(a, \"\")")
      program
    })
  let files =
    sandbox.with_files(sandbox.sandbox(), [
      #("/project/a.eyg", "missing_in_import"),
    ])
  let assert #(sandbox.Returned(Error(sdk.Failure(message:, ..))), _) =
    sandbox.run(work, files)
  assert string.contains(message, "missing_in_import")
  assert string.contains(message, "`!int_add` needs `Integer`")
}
