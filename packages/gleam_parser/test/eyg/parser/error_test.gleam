import birdie
import eyg/parser
import eyg/parser/diagnostic
import gleam/list
import gleam/option.{None, Some}

fn snap_error(source: String) -> String {
  case parser.all_from_string(source) {
    Error(reason) -> parser.format_error(reason, source)
    Ok(_) -> panic as { "expected a parse error for: " <> source }
  }
}

pub fn missing_equals_test() {
  snap_error("let x 5")
  |> birdie.snap(title: "missing equals in let binding")
}

pub fn missing_equals_multiline_test() {
  snap_error("let x\n5")
  |> birdie.snap(title: "missing equals — multiline let binding")
}

pub fn missing_arrow_test() {
  snap_error("(x) { x }")
  |> birdie.snap(title: "missing arrow in function definition")
}

pub fn missing_brace_after_arrow_test() {
  snap_error("(x) -> x")
  |> birdie.snap(title: "missing opening brace after arrow")
}

pub fn unclosed_function_body_test() {
  snap_error("(x) -> { x")
  |> birdie.snap(title: "unclosed function body")
}

pub fn perform_lowercase_test() {
  snap_error("perform log")
  |> birdie.snap(title: "perform with lowercase effect name")
}

pub fn perform_missing_name_test() {
  snap_error("perform")
  |> birdie.snap(title: "perform with no effect name")
}

pub fn handle_lowercase_test() {
  snap_error("handle log")
  |> birdie.snap(title: "handle with lowercase effect name")
}

pub fn handle_missing_name_test() {
  snap_error("handle")
  |> birdie.snap(title: "handle with no effect name")
}

pub fn builtin_missing_name_test() {
  snap_error("!")
  |> birdie.snap(title: "bang with no builtin name")
}

pub fn builtin_uppercase_name_test() {
  snap_error("!IntAdd")
  |> birdie.snap(title: "bang with uppercase builtin name")
}

pub fn invalid_cid_test() {
  snap_error("#notacid")
  |> birdie.snap(title: "hash with invalid CID")
}

pub fn invalid_release_version_test() {
  snap_error("@standard:")
  |> birdie.snap(title: "named release with missing version")
}

pub fn invalid_release_version_word_test() {
  snap_error("@standard:foo")
  |> birdie.snap(title: "named release with non-integer version")
}

pub fn invalid_pinned_release_test() {
  snap_error("@standard:3:notacid")
  |> birdie.snap(title: "pinned release with invalid CID")
}

pub fn invalid_import_path_test() {
  snap_error("import foo")
  |> birdie.snap(title: "import with non-string path")
}

pub fn invalid_import_number_test() {
  snap_error("import 42")
  |> birdie.snap(title: "import with number instead of string")
}

pub fn unexpected_character_test() {
  snap_error(" `x")
  |> birdie.snap(title: "unexpected character backtick")
}

pub fn unexpected_plus_test() {
  snap_error("5 + 3")
  |> birdie.snap(title: "infix plus is not valid EYG syntax")
}

pub fn unterminated_string_test() {
  snap_error(" \"hello world")
  |> birdie.snap(title: "unterminated string literal")
}

pub fn invalid_escape_test() {
  snap_error(" \"\\q\"")
  |> birdie.snap(title: "invalid escape sequence in string")
}

pub fn trailing_tokens_test() {
  snap_error("5 6")
  |> birdie.snap(title: "trailing tokens after complete expression")
}

pub fn unexpected_end_test() {
  case parser.all_from_string("let x =") {
    Error(reason) ->
      parser.format_error(reason, "let x =")
      |> birdie.snap(title: "unexpected end after let equals")
    Ok(_) -> panic as "expected error"
  }
}

pub fn unclosed_lambda_args_test() {
  snap_error("(x")
  |> birdie.snap(title: "unclosed lambda parameter list")
}

pub fn multiline_error_test() {
  snap_error("let x = 5\nlet y = 10\nperform log")
  |> birdie.snap(title: "error on third line of multiline program")
}

pub fn let_after_expression_test() {
  snap_error("let x = 1\n3\nlet y = 5\n{}")
  |> birdie.snap(title: "let after expression")
}

pub fn error_at_start_test() {
  snap_error("$")
  |> birdie.snap(title: "error at the start of the source")
}

// Each of these has one way to correct it, most were written by language models.
// The message has the same edits, so a test of the corrected program is a test of the message.

fn corrected(source: String) -> String {
  let assert Error(reason) = parser.all_from_string(source)
  case diagnostic.correct(reason, source) {
    #(_, Some(corrected)) -> corrected
    #(_, None) -> "not corrected"
  }
}

fn all_corrected(cases) {
  list.each(cases, fn(pair) {
    let #(source, expected) = pair
    assert corrected(source) == expected
    let assert Ok(_) = parser.all_from_string(expected)
  })
}

pub fn correct_branches_test() {
  all_corrected([
    #(
      "match x { A(_) -> { 1 } _ -> { 2 } }",
      "match x { A(_) -> { 1 } | (_) -> { 2 } }",
    ),
    #(
      "match x { A(_) -> { 1 } | _ -> { 2 } }",
      "match x { A(_) -> { 1 } | (_) -> { 2 } }",
    ),
    #(
      "match x { A(_) -> { 1 } (_) -> { 2 } }",
      "match x { A(_) -> { 1 } | (_) -> { 2 } }",
    ),
    #(
      "match x { A(_) -> { 1 } | B(_) -> { 2 } }",
      "match x { A(_) -> { 1 } B(_) -> { 2 } }",
    ),
    #(
      "match x { True -> { 1 } False -> { 2 } }",
      "match x { True(_) -> { 1 } False(_) -> { 2 } }",
    ),
    #(
      "match x { A(y) -> y B(_) -> 2 }",
      "match x { A(y) -> { y } B(_) -> { 2 } }",
    ),
    #("match x { A(y) { y } }", "match x { A(y) -> { y } }"),
    #("match x { A(y) => { y } }", "match x { A(y) -> { y } }"),
    #(
      "match x { A(_) -> { 1 } | (_) -> { 2 } B(_) -> { 3 } }",
      "match x { A(_) -> { 1 } B(_) -> { 3 } | (_) -> { 2 }\n}",
    ),
  ])
}

pub fn correct_default_branch_on_a_line_test() {
  all_corrected([
    #(
      "match x {\n  A({}) -> { 1 }\n  (_) -> { 2 }\n}",
      "match x {\n  A({}) -> { 1 }\n  | (_) -> { 2 }\n}",
    ),
    #(
      "let f = (x) -> {\n  match x {\n    A(_) -> { 1 }\n    (other) -> { g(other) }\n  }\n}\nf",
      "let f = (x) -> {\n  match x {\n    A(_) -> { 1 }\n    | (other) -> { g(other) }\n  }\n}\nf",
    ),
  ])
}

pub fn correct_extra_bracket_inside_another_test() {
  all_corrected([
    #("f({a: [1, 2]), b: 2})", "f({a: [1, 2], b: 2})"),
    #("g([f(1)), 2])", "g([f(1), 2])"),
    // This is closed too early and not too often.
    #("g([f(1), 2)", "g([f(1), 2])"),
  ])
}

pub fn correct_branches_for_values_test() {
  all_corrected([
    #(
      "match n { 0 -> { 1 } 5 -> { 2 } _ -> { 3 } }",
      "match !equal(n, 0) { True(_) -> { 1 } False(_) -> { match !equal(n, 5) { True(_) -> { 2 } False(_) -> { 3 } } } }",
    ),
    #(
      "match f(x) { \"a\" -> { 1 } | (_) -> { 2 } }",
      "let value = f(x) match !equal(value, \"a\") { True(_) -> { 1 } False(_) -> { 2 } }",
    ),
    #(
      "match xs { [] -> { 0 } [x, ..rest] -> { x } }",
      "match !list_pop(xs) { Error(_) -> { 0 } Ok({head: x, tail: rest}) -> { x } }",
    ),
    #(
      "match xs { [head, ...tail] -> { head } _ -> { 0 } }",
      "match !list_pop(xs) { Ok({head, tail}) -> { head } Error(_) -> { 0 } }",
    ),
    #(
      "match !string_split(t, \"\") { {head, tail} -> { head } }",
      "let {head, tail} = !string_split(t, \"\")  head  ",
    ),
  ])
}

pub fn correct_names_test() {
  all_corrected([
    #("let itemCount = 1\nitemCount", "let item_count = 1\nitem_count"),
    #("let N = 1\nN", "let n = 1\nn"),
    #("(A, B) -> { A }", "(a, b) -> { a }"),
    #("let n = 2\nlet N = 1\nN", "let n = 2\nlet n_value = 1\nn_value"),
    #("let todo = 1\ntodo", "let remaining = 1\nremaining"),
    #("{\"first name\": 1}", "{first_name: 1}"),
    #("[{Add: 5}]", "[Add(5)]"),
  ])
}

pub fn correct_functions_test() {
  all_corrected([
    #("let f = () -> { 1 }\nf()", "let f = (_) -> { 1 }\nf({})"),
    #("(x) -> x", "(x) -> { x }"),
    #("(x) { x }", "(x) -> { x }"),
    #("(x) -> {name: x}", "(x) -> { {name: x} }"),
    #("let f(x) = g(x)\nf", "let f = (x) -> { g(x) }\nf"),
    #("let f = (x: Int) -> { x }\nf", "let f = (x) -> { x }\nf"),
    #("let rec f = (n) -> { f(n) }\nf", "let f = !fix((f, n) -> { f(n) })\nf"),
    #(
      "let x = 1\n(n) -> { x }",
      "let x = 1\nlet function = (n) -> { x }\nfunction",
    ),
    #("True {}", "True({})"),
    #("f(a b)", "f(a, b)"),
  ])
}

pub fn correct_bindings_test() {
  all_corrected([
    #("let x = 1;\nx", "let x = 1\nx"),
    #("let x = 1 in x", "let x = 1 x"),
    #("let x: Int = 1\nx", "let x = 1\nx"),
    #("const x = 1\nx", "let x = 1\nx"),
    #("let x = { let y = 1 y }\nx", "let x =  let y = 1 y \nx"),
    #("let x = (1)\nx", "let x = 1\nx"),
    #("let x = 1", "let x = 1\nx"),
  ])
}

pub fn correct_operators_test() {
  all_corrected([
    #("a + b * c - 1", "!int_subtract(!int_add(a, !int_multiply(b, c)), 1)"),
    #("\"a\" + b + \"c\"", "!string_append(!string_append(\"a\", b), \"c\")"),
    #("f(x).y == 5", "!equal(f(x).y, 5)"),
    #("-n", "!int_subtract(0, n)"),
    #(
      "if a < b { 1 } else { 2 }",
      "match !int_compare(a, b) { Lt(_) -> { 1 } | (_) -> { 2 } }",
    ),
    #(
      "if a <= b then 1 else 2",
      "match !int_compare(a, b) { Gt(_) -> { 2 } | (_) -> { 1 } }",
    ),
    #(
      "if ok { 1 } else if other { 2 } else { 3 }",
      "match ok { True(_) -> { 1 } False(_) -> { match other { True(_) -> { 2 } False(_) -> { 3 } } } }",
    ),
  ])
}

pub fn correct_lists_and_records_test() {
  all_corrected([
    #("{..state, pc: 1}", "{pc: 1, ..state}"),
    #("{..state}", "state"),
    #("let list = 1\n[..a, b]", "let list = 1\nlist.append(a, [b])"),
    #("let list = 1\n[a, ..b, c]", "let list = 1\n[a, ..list.append(b, [c])]"),
    #("[a, ...b]", "[a, ..b]"),
    #("[1 2]", "[1, 2]"),
    #("{1, 2}", "{first: 1, second: 2}"),
    #("{p.name, p.age}", "{name: p.name, age: p.age}"),
    #(
      "({head: {a, b}, tail}) -> { a }",
      "({head, tail}) -> { let {a, b} = head  a }",
    ),
  ])
}

pub fn correct_text_test() {
  all_corrected([
    #("'hello'", "\"hello\""),
    #("\"a\\d\"", "\"a\\\\d\""),
    #("# note\n1", "// note\n1"),
    #("let x = \\\"a\\\"\\nx", "let x = \"a\"\nx"),
  ])
}

pub fn correct_brackets_test() {
  all_corrected([
    #("f(1", "f(1)"),
    #("f(1))", "f(1)"),
    #("let a = f(1\nlet b = 2\nb", "let a = f(1)\nlet b = 2\nb"),
    #("let f = (x) -> { [x }\nf", "let f = (x) -> { [x] }\nf"),
    #(
      "match x {\n  A(_) -> {\n    f(1\n  }\n  B(_) -> { 2 }\n}",
      "match x {\n  A(_) -> {\n    f(1)\n  }\n  B(_) -> { 2 }\n}",
    ),
  ])
}

pub fn correct_builtins_test() {
  all_corrected([
    #("!Exec(1)", "perform Exec(1)"),
    #("perform !int_add(1, 2)", "!int_add(1, 2)"),
  ])
}

/// All mistakes are found at once and a kind of mistake is only explained once.
pub fn many_mistakes_test() {
  snap_error(
    "let {list} = @standard
let lineTotal = (order) -> {
  if order.count > 10 { order.price * 9 } else { order.price * 10 };
}
let pick = (items) -> {
  match items {
    [] -> None
    [first, ..rest] -> Some(first)
  }
}
let kind = (code) -> {
  match code {
    \"a\" -> { {name: \"first\", ..code} }
    _ -> { \"none\" }
  }
}
list.map(orders, lineTotal)",
  )
  |> birdie.snap(title: "many mistakes in one program")
}

/// Labels are at the positions of the program as it was written.
pub fn position_after_corrections_test() {
  snap_error("let aB = 1;\nlet cD = [aB aB];\nmatch cD {\n  _ -> { xs[0] }\n}")
  |> birdie.snap(title: "positions after corrections")
}

pub fn long_line_test() {
  snap_error(
    "let text = \"this line is long enough that only the part around the mistake is shown\" let value = itemCount + 1 let more = \"and the rest of it is cut off\" value",
  )
  |> birdie.snap(title: "a long line")
}

pub fn nested_pattern_test() {
  snap_error("match x {\n  Ok(Some(y)) -> { y }\n}")
  |> birdie.snap(title: "a tag in a pattern")
}

pub fn index_test() {
  snap_error("let parts = f(x)\nlet first = parts[0]\nfirst")
  |> birdie.snap(title: "an index")
}

pub fn handler_test() {
  snap_error("handle work({}) with { Log(m) -> { m } }")
  |> birdie.snap(title: "handler for another language")
}

/// Types are written `[Ok: {exit: Integer}]`, this is copied into programs.
pub fn tag_written_as_a_type_test() {
  all_corrected([
    #(
      "{method: GET: {}, port: [None: {}], scheme: HTTPS: {}}",
      "{method: GET({}), port: None({}), scheme: HTTPS({})}",
    ),
    #("[Some: x]", "Some(x)"),
    #(
      "match r { Ok: {exit} -> { exit } Error: _ -> { 1 } }",
      "match r { Ok({exit}) -> { exit } Error(_) -> { 1 } }",
    ),
  ])
}

pub fn function_word_test() {
  all_corrected([
    #("let f = fn(x) -> { x }\nf", "let f = (x) -> { x }\nf"),
    #("let f = x -> { x }\nf", "let f = (x) -> { x }\nf"),
    #(
      "letrec f = (n) -> { f(n) }\nf(3)",
      "let f = !fix((f, n) -> { f(n) })\nf(3)",
    ),
  ])
}

pub fn list_patterns_from_other_languages_test() {
  all_corrected([
    #(
      "match xs { x :: rest -> { x } [] -> { 0 } }",
      "match !list_pop(xs) { Ok({head: x, tail: rest}) -> { x } Error(_) -> { 0 } }",
    ),
    #(
      "match xs { [] -> { 0 } [h | t] -> { h } }",
      "match !list_pop(xs) { Error(_) -> { 0 } Ok({head: h, tail: t}) -> { h } }",
    ),
  ])
}

pub fn boolean_branches_test() {
  all_corrected([
    #(
      "match b { true -> { 1 } false -> { 2 } }",
      "match b { True(_) -> { 1 } False(_) -> { 2 } }",
    ),
  ])
}

pub fn perform_after_handle_test() {
  all_corrected([#("handle perform Log(1)", "perform Log(1)")])
}

pub fn record_in_two_brackets_test() {
  all_corrected([#("f(({a: 1, b: 2}))", "f({a: 1, b: 2})")])
}

/// Only the name changes, `Ok` in the branch is still a tag.
pub fn name_that_is_also_a_tag_test() {
  all_corrected([
    #(
      "let Ok = 5\nmatch a { Ok(x) -> { Ok } Error(_) -> { Ok(1) } }",
      "let ok = 5\nmatch a { Ok(x) -> { ok } Error(_) -> { Ok(1) } }",
    ),
  ])
}

pub fn path_of_a_package_test() {
  snap_error("let list = @std/list\nlist.map")
  |> birdie.snap(title: "the path of a package")
}
