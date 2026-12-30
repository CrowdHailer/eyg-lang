import eyg/analysis/inference/levels_j/contextual as j
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/debug
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/isomorphic as t
import eyg/ir/tree as ir
import eyg/parser
import gleam/dict
import gleam/list
import gleeunit/should

fn parse(src) {
  src
  |> parser.all_from_string()
  |> should.be_ok()
}

fn do_resolve(analysis: j.Analysis(_)) {
  let acc = analysis.tree
  let bindings = analysis.bindings
  let acc = ir.get_annotation(acc)
  let #(_, acc) =
    list.map_fold(acc, bindings, fn(bindings, node) {
      let #(error, typed, effect, env) = node
      // let #(s, typed) = j.instantiate(scheme, s)
      // TODO do I need state
      let typed = binding.resolve(typed, bindings)
      // let #(s, effect) = j.instantiate(effect, s)

      let effect = binding.resolve(effect, bindings)
      #(bindings, #(error, typed, effect, env))
    })
  acc
}

fn drop_env(results) {
  list.map(results, fn(r) {
    let #(error, type_, eff, _env) = r
    #(error, type_, eff)
  })
}

fn do_render(results) {
  list.map(results, fn(r) {
    let #(error, type_, eff) = r
    #(error, debug.mono(type_), debug.effect(eff))
  })
}

fn calc(source, eff) {
  let context = j.Context(..j.pure(), eff:)
  source
  |> parse
  |> j.check_with_references(context, dict.new(), _)
  |> do_resolve()
  |> drop_env()
  |> do_render()
}

fn do_calc(source, eff, bindings) {
  let context = j.Context(..j.pure(), eff:, bindings:)
  source
  |> parse
  |> j.check_with_references(context, dict.new(), _)
  |> do_resolve()
  |> drop_env()
  |> do_render()
}

fn ok(type_, eff) {
  #(Ok(Nil), type_, eff)
}

pub fn variable_test() {
  "x"
  |> calc(t.Empty)
  |> should.equal([#(Error(error.MissingVariable("x")), "0", "")])
}

pub fn literal_test() {
  "5"
  |> calc(t.Empty)
  |> should.equal([ok("Integer", "")])

  "\"hello\""
  |> calc(t.Empty)
  |> should.equal([ok("String", "")])
  // binary needs parsing to test
}

pub fn expectation_constrains_the_result_test() {
  let context = j.pure() |> j.with_expected_type(t.String)
  let assert j.Done(analysis) = j.check(context, parse("5"))
  assert j.all_errors(analysis)
    == [
      #(analysis.original.1, error.TypeMismatch(t.Integer, t.String)),
    ]
}

pub fn block_drops_only_the_last_todo_error_test() {
  let source = #(
    ir.Let("x", #(ir.Vacant, "value"), #(ir.Vacant, "tail")),
    "block",
  )
  let assert j.Done(block) = j.check_block(j.pure(), source)
  assert j.all_errors(block) == [#("value", error.Todo)]
}

pub fn block_keeps_all_errors_when_the_last_is_not_todo_test() {
  let source = #(
    ir.Let("x", #(ir.Vacant, "value"), #(ir.Variable("missing"), "tail")),
    "block",
  )
  let assert j.Done(block) = j.check_block(j.pure(), source)
  assert j.all_errors(block)
    == [#("value", error.Todo), #("tail", error.MissingVariable("missing"))]
}

pub fn info_at_resolves_type_and_effect_test() {
  let effect = t.EffectExtend("Log", #(t.String, t.Integer), t.Empty)
  let context = j.pure() |> j.with_effect("Log", t.String, t.Integer)
  let source = parse("perform Log(\"hello\")")
  let assert j.Done(analysis) = j.check(context, source)

  assert j.info_at(analysis, source.1)
    == Ok(j.NodeInfo(Ok(Nil), t.Integer, effect, []))
  assert j.type_at(analysis, source.1) == Ok(t.Integer)
}

pub fn info_at_preserves_scope_test() {
  let source = #(
    ir.Let("x", #(ir.Integer(5), "value"), #(ir.Variable("x"), "body")),
    "root",
  )
  let assert j.Done(analysis) = j.check(j.pure(), source)

  assert j.info_at(analysis, "body")
    == Ok(j.NodeInfo(Ok(Nil), t.Integer, t.Empty, [#("x", t.Integer)]))
  assert j.scope_at(analysis, "body") == Ok([#("x", t.Integer)])
  assert j.info_at(analysis, "absent") == Error(Nil)
}

pub fn failed_expectation_retains_bindings_and_resolves_errors_test() {
  let #(arg, bindings) = binding.mono(1, dict.new())
  let context =
    j.Context(..j.pure(), bindings:)
    |> j.with_expected_type(t.Fun(arg, t.Empty, t.List(arg)))
  let source = parse("(x) -> { !string_uppercase(x) }")
  let assert j.Done(analysis) = j.check(context, source)
  let reason = error.TypeMismatch(t.String, t.List(t.String))

  assert binding.resolve(arg, analysis.bindings) == t.String
  assert j.info_at(analysis, source.1)
    == Ok(
      j.NodeInfo(Error(reason), t.Fun(t.String, t.Empty, t.String), t.Empty, []),
    )
  assert j.all_errors(analysis) == [#(source.1, reason)]
}

pub fn failed_application_retains_partial_constraints_test() {
  let source = parse("(f) -> { !int_add(f(1), 1) }((x) -> { \"hello\" })")
  let assert #(ir.Apply(_, argument), _) = source
  let assert j.Done(analysis) = j.check(j.pure(), source)

  assert j.type_at(analysis, argument.1)
    == Ok(t.Fun(t.Integer, t.Empty, t.String))
  assert j.all_errors(analysis)
    == [#(source.1, error.TypeMismatch(t.String, t.Integer))]
}

pub fn failed_effect_check_retains_partial_constraints_test() {
  let #(field, bindings) = binding.mono(1, dict.new())
  let lift = t.record([#("x", field), #("y", t.Integer)])
  let context =
    j.Context(..j.pure(), bindings:)
    |> j.with_effect("Ping", lift, t.unit)
  let source = parse("perform Ping({x: 1, y: \"bad\"})")
  let assert j.Done(analysis) = j.check(context, source)

  assert binding.resolve(field, analysis.bindings) == t.Integer
  assert j.all_errors(analysis)
    == [#(source.1, error.TypeMismatch(t.String, t.Integer))]
}

pub fn simple_function_test() {
  "(_) -> { 5 }"
  |> calc(t.Empty)
  |> should.equal([ok("(0) -> Integer", ""), ok("Integer", "")])

  "(x) -> { x }(5)"
  |> calc(t.Empty)
  |> should.equal([
    ok("Integer", ""),
    ok("(Integer) -> Integer", ""),
    ok("Integer", ""),
    ok("Integer", ""),
  ])

  "(x, _) -> {
    x
  }(1, \"\")"
  |> calc(t.Empty)
  |> should.equal([
    ok("Integer", ""),
    ok("(String) -> Integer", ""),
    ok("(Integer, String) -> Integer", ""),
    ok("(String) -> Integer", ""),
    ok("Integer", ""),
    ok("Integer", ""),
    ok("String", ""),
  ])

  "(_, z) -> {
    z
  }(1, \"\")"
  |> calc(t.Empty)
  |> should.equal([
    ok("String", ""),
    ok("(String) -> String", ""),
    ok("(Integer, String) -> String", ""),
    ok("(String) -> String", ""),
    ok("String", ""),
    ok("Integer", ""),
    ok("String", ""),
  ])
}

pub fn top_level_polymorphic_function_test() {
  let assert j.Done(identity) =
    j.check(j.pure(), ir.lambda("x", ir.variable("x")))
  assert t.Fun(t.Var(#(True, 0)), t.Empty, t.Var(#(True, 0)))
    == j.poly_type(identity)
}

pub fn let_test() {
  "let x = 5
  let y = \"\"
  x"
  |> calc(t.Empty)
  |> should.equal([
    ok("Integer", ""),
    ok("Integer", ""),
    ok("Integer", ""),
    ok("String", ""),
    ok("Integer", ""),
  ])

  "let x = 5
  let x = \"\"
  x"
  |> calc(t.Empty)
  |> should.equal([
    ok("String", ""),
    ok("Integer", ""),
    ok("String", ""),
    ok("String", ""),
    ok("String", ""),
  ])
}

pub fn let_polymorphism_test() {
  "let f = (x) -> { x }
  let y = f(3)
  f(\"hey\")"
  |> calc(t.Empty)
  |> should.equal([
    ok("String", ""),
    ok("(0) -> 0", ""),
    ok("0", ""),
    ok("String", ""),
    ok("Integer", ""),
    ok("(Integer) -> Integer", ""),
    ok("Integer", ""),
    ok("String", ""),
    ok("(String) -> String", ""),
    ok("String", ""),
  ])
}

// // compound types

pub fn list_test() {
  "[]"
  |> calc(t.Empty)
  |> should.equal([ok("List(0)", "")])

  "[3]"
  |> calc(t.Empty)
  |> should.equal([
    ok("List(Integer)", ""),
    ok("(List(Integer)) -> List(Integer)", ""),
    ok("(Integer, List(Integer)) -> List(Integer)", ""),
    ok("Integer", ""),
    ok("List(Integer)", ""),
  ])
}

pub fn list_polymorphism_test() {
  "let x = 5
  let l = [x]
  l"
  |> calc(t.Empty)
  |> should.equal([
    ok("List(Integer)", ""),
    ok("Integer", ""),
    ok("List(Integer)", ""),
    ok("List(Integer)", ""),
    ok("(List(Integer)) -> List(Integer)", ""),
    ok("(Integer, List(Integer)) -> List(Integer)", ""),
    ok("Integer", ""),
    ok("List(Integer)", ""),
    ok("List(Integer)", ""),
  ])

  "let l = [(x) -> { x }]
  l"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "List((10 <..11>) -> 10)", ""),
    #(Ok(Nil), "List((3 <..4>) -> 3)", ""),
    #(Ok(Nil), "(List((3 <..4>) -> 3)) -> List((3 <..4>) -> 3)", ""),
    #(
      Ok(Nil),
      "((3 <..4>) -> 3, List((3 <..4>) -> 3)) -> List((3 <..4>) -> 3)",
      "",
    ),
    #(Ok(Nil), "(3) -> 3", ""),
    #(Ok(Nil), "3", ""),
    #(Ok(Nil), "List((3 <..4>) -> 3)", ""),
    #(Ok(Nil), "List((10 <..11>) -> 10)", ""),
  ])
}

pub fn record_test() {
  "{}"
  |> calc(t.Empty)
  |> should.equal([ok("{}", "")])

  "{a: 3}"
  |> calc(t.Empty)
  |> should.equal([
    ok("{a: Integer}", ""),
    ok("({}) -> {a: Integer}", ""),
    ok("(Integer, {}) -> {a: Integer}", ""),
    ok("Integer", ""),
    ok("{}", ""),
  ])
}

pub fn record_unification_test() {
  "({a,b}) -> { a }({a: 1, b:\"\"}) "
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "({a: Integer, b: String}) -> Integer", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "({a: Integer, b: String}) -> Integer", ""),
    #(Ok(Nil), "{a: Integer, b: String}", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "String", ""),
    #(Ok(Nil), "({b: String, a: Integer}) -> String", ""),
    #(Ok(Nil), "{a: Integer, b: String}", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "{a: Integer, b: String}", ""),
    #(Ok(Nil), "({b: String}) -> {a: Integer, b: String}", ""),
    #(Ok(Nil), "(Integer, {b: String}) -> {a: Integer, b: String}", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "{b: String}", ""),
    #(Ok(Nil), "({}) -> {b: String}", ""),
    #(Ok(Nil), "(String, {}) -> {b: String}", ""),
    #(Ok(Nil), "String", ""),
    #(Ok(Nil), "{}", ""),
  ])
}

pub fn select_test() {
  "{name: 5}.name"
  |> calc(t.Empty)
  |> should.equal([
    ok("Integer", ""),
    ok("({name: Integer}) -> Integer", ""),
    ok("{name: Integer}", ""),
    ok("({}) -> {name: Integer}", ""),
    ok("(Integer, {}) -> {name: Integer}", ""),
    ok("Integer", ""),
    ok("{}", ""),
  ])

  "x.name"
  |> calc(t.Empty)
  |> should.equal([
    ok("0", ""),
    ok("({name: 0, ..1}) -> 0", ""),
    #(Error(error.MissingVariable("x")), "{name: 0, ..1}", ""),
  ])

  "{}.name"
  |> calc(t.Empty)
  // You could unify with return type if it exists
  |> should.equal([
    #(Error(error.MissingRow("name")), "3", ""),
    #(Ok(Nil), "({name: 0, ..1}) -> 0", ""),
    #(Ok(Nil), "{}", ""),
  ])
  // cant have bare .name because white space will join it to previous thing
}

// Comparing r and s extends r's existing row with b inside the younger scope.
// Since same captures r, its b field must not be generalised: both calls must
// agree on the type of r.b.
pub fn captured_record_field_is_not_generalised_test() {
  let source =
    "(r) -> {
      let _ = r.a
      let same = (s) -> {
        let _ = s.b
        !equal(r, s)
      }
      let _ = same({a: 1, b: 1})
      same({a: 1, b: \"\"})
    }"
  let assert j.Done(analysis) = j.check(j.pure(), parse(source))
  j.all_errors(analysis)
  |> list.map(fn(entry) { entry.1 })
  |> should.equal([error.TypeMismatch(t.String, t.Integer)])
}

pub fn tag_test() {
  "Ok"
  |> calc(t.Empty)
  |> should.equal([ok("(0) -> [Ok: 0 | ..1]", "")])

  "Ok(8)"
  |> calc(t.Empty)
  |> should.equal([
    ok("[Ok: Integer | ..1]", ""),
    ok("(Integer) -> [Ok: Integer | ..1]", ""),
    ok("Integer", ""),
  ])
}

pub fn builtin_test() {
  "!int_add"
  |> calc(t.Empty)
  |> should.equal([ok("(Integer, Integer) -> Integer", "")])

  "!int_add(1, 2)"
  |> calc(t.Empty)
  |> should.equal([
    ok("Integer", ""),
    ok("(Integer) -> Integer", ""),
    ok("(Integer, Integer) -> Integer", ""),
    ok("Integer", ""),
    ok("Integer", ""),
  ])

  let state = dict.new()
  let #(var, state) = binding.mono(0, state)
  "!int_add(1, 2)"
  |> do_calc(var, state)
  |> should.equal([
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "(Integer) -> Integer", ""),
    #(Ok(Nil), "(Integer, Integer) -> Integer", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "Integer", ""),
  ])

  "match !string_split_once(\"a:b\", \":\") {
    Ok(parts) -> { parts.pre }
    Error(_) -> { \"\" }
  }"
  |> calc(t.Empty)
  |> list.first
  |> should.equal(Ok(ok("String", "")))

  "!not_a_thing"
  |> calc(t.Empty)
  |> should.equal([#(Error(error.MissingBuiltin("not_a_thing")), "0", "")])
}

pub fn fix_test() {
  "!fix"
  |> calc(t.Empty)
  |> should.equal([
    ok("(((0 <..1>) -> 2, 0 <..1>) -> 2, 0 <..1>) -> 2", ""),
  ])

  "!fix((self, x) -> { !int_add(x, 1) })"
  |> calc(t.Empty)
  |> list.first
  |> should.equal(Ok(ok("(Integer) -> Integer", "")))
}

pub fn fix_of_non_function_test() {
  "!fix((x) -> { !int_add(x, 1) })"
  |> calc(t.Empty)
  |> list.first
  |> should.equal(
    Ok(#(
      Error(error.TypeMismatch(t.Integer, t.Fun(t.Var(0), t.Var(1), t.Var(2)))),
      "12",
      "",
    )),
  )
}

pub fn recursive_function_test() {
  "!fix((self, n) -> {
    match !int_compare(n, 0) {
      Gt(_) -> { !int_multiply(n, self(!int_subtract(n, 1))) }
      | (_) -> { 1 }
    }
  })"
  |> calc(t.Empty)
  |> list.first
  |> should.equal(Ok(ok("(Integer) -> Integer", "")))
}

// Applying the self reference runs the constructor again, so an effectful
// constructor performs its effects on every recursive call, where the type of
// the built function does not describe them. The constructor has to be pure.
pub fn fix_of_effectful_constructor_test() {
  "!fix((self) -> {
    let _ = perform Log(1)
    let loop = (x) -> { x }
    loop
  })"
  |> calc(t.EffectExtend("Log", #(t.Integer, t.unit), t.Empty))
  |> list.first
  |> should.equal(Ok(#(Error(error.MissingRow("Log")), "15", "")))
}

// (x) -<Log String {}, Alert String 0, ..1> List(x)
pub fn perform_test() {
  let state = dict.new()
  let #(var, state) = binding.mono(0, state)
  "perform Log(\"thing\")"
  |> do_calc(var, state)
  |> should.equal([
    #(Ok(Nil), "2", "Log(↑String ↓2)"),
    #(Ok(Nil), "(String <Log(↑String ↓2)>) -> 2", ""),
    #(Ok(Nil), "String", ""),
  ])
}

pub fn perform_unifys_with_env_test() {
  "perform Log(5)"
  |> calc(t.EffectExtend("Log", #(t.String, t.Record(t.Empty)), t.Empty))
  |> should.equal([
    #(Error(error.TypeMismatch(t.Integer, t.String)), "1", "Log(↑Integer ↓1)"),
    #(Ok(Nil), "(Integer <Log(↑Integer ↓1)>) -> 1", ""),
    #(Ok(Nil), "Integer", ""),
  ])
}

// Ping extends the effect row already containing Other. Its reply is one value,
// so binding it with let must not allow Integer and String uses independently.
pub fn effect_reply_is_not_generalised_test() {
  "(_) -> {
    let _ = perform Other({})
    let x = perform Ping({})
    let _ = !int_add(x, 1)
    !equal(x, \"\")
  }"
  |> calc(t.Empty)
  |> should.equal([
    ok("(0 <Other(↑{} ↓3), Ping(↑{} ↓Integer)>) -> 26", ""),
    ok("26", ""),
    ok("3", "Other(↑{} ↓3)"),
    ok("({} <Other(↑{} ↓3)>) -> 3", ""),
    ok("{}", ""),
    ok("26", ""),
    ok("Integer", "Ping(↑{} ↓Integer)"),
    ok("({} <Ping(↑{} ↓Integer)>) -> Integer", ""),
    ok("{}", ""),
    ok("26", ""),
    ok("Integer", ""),
    ok("(Integer) -> Integer", ""),
    ok("(Integer, Integer) -> Integer", ""),
    ok("Integer", ""),
    ok("Integer", ""),
    #(Error(error.TypeMismatch(t.String, t.Integer)), "26", ""),
    ok("(Integer) -> [True: {} | False: {}]", ""),
    ok("(Integer, Integer) -> [True: {} | False: {}]", ""),
    ok("Integer", ""),
    ok("String", ""),
  ])
}

pub fn only_unknown_effect_test() {
  "(f) -> {
    f(5)
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "((Integer <..1>) -> 2 <..1>) -> 2", ""),
    #(Ok(Nil), "2", "..1"),
    #(Ok(Nil), "(Integer <..1>) -> 2", ""),
    #(Ok(Nil), "Integer", ""),
  ])
}

pub fn combine_effect_test() {
  "(_) -> {
    let x = perform Log(\"info\")
    perform Foo(5)
  }"
  |> calc(t.Var(-1))
  |> should.equal([
    #(Ok(Nil), "(0 <Log(↑String ↓3), Foo(↑Integer ↓13)>) -> 13", ""),
    #(Ok(Nil), "13", ""),
    #(Ok(Nil), "3", "Log(↑String ↓3)"),
    #(Ok(Nil), "(String <Log(↑String ↓3)>) -> 3", ""),
    #(Ok(Nil), "String", ""),
    #(Ok(Nil), "13", "Foo(↑Integer ↓13)"),
    #(Ok(Nil), "(Integer <Foo(↑Integer ↓13)>) -> 13", ""),
    #(Ok(Nil), "Integer", ""),
  ])

  "(_) -> {
    perform Foo(perform Log(\"info\"))
  }"
  |> calc(t.Var(-1))
  |> should.equal([
    #(Ok(Nil), "(0 <Log(↑String ↓12), Foo(↑12 ↓13)>) -> 13", ""),
    #(Ok(Nil), "13", "Foo(↑12 ↓13)"),
    #(Ok(Nil), "(12 <Foo(↑12 ↓13)>) -> 13", ""),
    #(Ok(Nil), "12", "Log(↑String ↓12)"),
    #(Ok(Nil), "(String <Log(↑String ↓12)>) -> 12", ""),
    #(Ok(Nil), "String", ""),
  ])
}

pub fn combine_with_pure_test() {
  "(_) -> {
    let _ = (x) -> {
      x
    }(5)
    perform Log(\"info\")
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "(0 <Log(↑String ↓7)>) -> 7", ""),
    #(Ok(Nil), "7", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "(Integer) -> Integer", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "7", "Log(↑String ↓7)"),
    #(Ok(Nil), "(String <Log(↑String ↓7)>) -> 7", ""),
    #(Ok(Nil), "String", ""),
  ])
}

pub fn combine_unknown_effect_test() {
  "(f) -> {
    let x = f(\"info\")
    perform Foo(5)
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(
      Ok(Nil),
      "((String <Foo(↑Integer ↓5), ..6>) -> 2 <Foo(↑Integer ↓5), ..6>) -> 5",
      "",
    ),
    #(Ok(Nil), "5", ""),
    #(Ok(Nil), "2", "Foo(↑Integer ↓5), ..6"),
    #(Ok(Nil), "(String <Foo(↑Integer ↓5), ..6>) -> 2", ""),
    #(Ok(Nil), "String", ""),
    #(Ok(Nil), "5", "Foo(↑Integer ↓5)"),
    #(Ok(Nil), "(Integer <Foo(↑Integer ↓5)>) -> 5", ""),
    #(Ok(Nil), "Integer", ""),
  ])

  "(f) -> {
    f(perform Log(\"info\"))
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(
      Ok(Nil),
      "((3 <Log(↑String ↓3), ..4>) -> 7 <Log(↑String ↓3), ..4>) -> 7",
      "",
    ),
    #(Ok(Nil), "7", "Log(↑String ↓3), ..4"),
    #(Ok(Nil), "(3 <Log(↑String ↓3), ..4>) -> 7", ""),
    #(Ok(Nil), "3", "Log(↑String ↓3)"),
    #(Ok(Nil), "(String <Log(↑String ↓3)>) -> 3", ""),
    #(Ok(Nil), "String", ""),
  ])
}

pub fn first_class_function_with_effects_test() {
  let state = dict.new()
  let #(var, state) = binding.mono(0, state)
  "(f) -> {
    f({})
  }"
  |> do_calc(var, state)
  |> should.equal([
    #(Ok(Nil), "(({} <..2>) -> 3 <..2>) -> 3", ""),
    #(Ok(Nil), "3", "..2"),
    #(Ok(Nil), "({} <..2>) -> 3", ""),
    #(Ok(Nil), "{}", ""),
  ])

  "(f) -> {
    (_) -> {
      f({})
    }
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "(({} <..3>) -> 4, 2 <..3>) -> 4", ""),
    #(Ok(Nil), "(2 <..3>) -> 4", ""),
    #(Ok(Nil), "4", "..3"),
    #(Ok(Nil), "({} <..3>) -> 4", ""),
    #(Ok(Nil), "{}", ""),
  ])
}

fn check_with_print(source) {
  let context = j.pure() |> j.with_effect("Print", t.String, t.unit)
  let assert j.Done(analysis) = j.check(context, parse(source))
  let reasons = list.map(j.all_errors(analysis), fn(error) { error.1 })
  #(debug.mono(j.type_(analysis)), reasons)
}

// An arrow can call a function that came as an earlier argument, or as the
// reply to an effect. It has the effects of that function, so let must not close
// its row.
pub fn let_keeps_the_effects_of_an_earlier_argument_test() {
  assert check_with_print(
      "let call = (f, x) -> { f(x) }
      call",
    )
    == #("((6 <..7>) -> 8 <..9>, 6 <..7>) -> 8", [])

  let #(_, reasons) =
    check_with_print(
      "let call = (f, x) -> { f(x) }
      call((x) -> { perform Nope(x) }, \"a\")",
    )
  assert reasons == [error.MissingRow("Nope")]
}

pub fn let_keeps_the_reply_type_of_an_earlier_argument_test() {
  let #(_, reasons) =
    check_with_print(
      "let call = (f, x) -> { f(x) }
      !int_add(call((x) -> { perform Print(x) }, \"a\"), 1)",
    )
  assert reasons == [error.TypeMismatch(t.unit, t.Integer)]
}

pub fn let_keeps_the_effects_of_a_function_from_a_reply_test() {
  let #(_, reasons) =
    check_with_print(
      "let make = (_) -> {
        let f = perform Get({})
        let g = (x) -> { f(x) }
        g
      }
      let go = handle Get(
        (_, resume) -> { resume((x) -> { perform Nope(x) }) },
        (_) -> { make({}) }
      )
      go(\"a\")",
    )
  assert reasons == [error.MissingRow("Nope")]
}

pub fn an_earlier_argument_can_still_be_called_test() {
  assert check_with_print(
      "let call = (f, x) -> { f(x) }
      {
        number: call((x) -> { !int_add(x, 1) }, 2),
        text: call((x) -> { !string_append(x, \"!\") }, \"hi\")
      }",
    )
    == #("{number: Integer, text: String}", [])

  let #(_, reasons) =
    check_with_print(
      "let call = (f, x) -> { f(x) }
      let _ = call((x) -> { perform Print(x) }, \"a\")
      handle Nope(
        (value, resume) -> { resume(value) },
        (_) -> { call((x) -> { perform Nope(x) }, \"a\") }
      )",
    )
  assert reasons == []
}

// How do I explain in the written word
pub fn unify_fn_arg_test() {
  "(_) -> {
    (f) -> { f(1) }((x) -> { \"\" })
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "(0) -> String", ""),
    #(Ok(Nil), "String", ""),
    #(Ok(Nil), "((Integer <..1>) -> String <..1>) -> String", ""),
    // not sure this effect should be here
    #(Ok(Nil), "String", "..1"),
    #(Ok(Nil), "(Integer <..1>) -> String", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "(Integer) -> String", ""),
    #(Ok(Nil), "String", ""),
  ])
}

pub fn poly_in_effect_test() {
  "(_) -> {
    let do = (f) -> { f(1) }
    let _ = do((x) -> {  perform Bar(5)  })
    do((x) -> { perform Foo(5) })
  }"
  |> calc(t.Empty)
  |> should.equal([
    #(Ok(Nil), "(0 <Bar(↑Integer ↓7), Foo(↑Integer ↓29)>) -> 29", ""),
    #(Ok(Nil), "29", ""),
    #(Ok(Nil), "((Integer <..3>) -> 4 <..3>) -> 4", ""),
    #(Ok(Nil), "4", "..3"),
    #(Ok(Nil), "(Integer <..3>) -> 4", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "29", ""),
    #(Ok(Nil), "7", "Bar(↑Integer ↓7)"),
    #(
      Ok(Nil),
      "(\n  (Integer <Bar(↑Integer ↓7), Foo(↑Integer ↓29), ..30>) -> 7\n  <Bar(↑Integer ↓7), Foo(↑Integer ↓29), ..30>,\n) -> 7",
      "",
    ),
    #(Ok(Nil), "(Integer <Bar(↑Integer ↓7)>) -> 7", ""),
    #(Ok(Nil), "7", "Bar(↑Integer ↓7)"),
    #(Ok(Nil), "(Integer <Bar(↑Integer ↓7)>) -> 7", ""),
    #(Ok(Nil), "Integer", ""),
    #(Ok(Nil), "29", "Foo(↑Integer ↓29)"),
    #(
      Ok(Nil),
      "(\n  (Integer <Foo(↑Integer ↓29), Bar(↑Integer ↓7), ..30>) -> 29\n  <Foo(↑Integer ↓29), Bar(↑Integer ↓7), ..30>,\n) -> 29",
      "",
    ),
    #(Ok(Nil), "(Integer <Foo(↑Integer ↓29)>) -> 29", ""),
    #(Ok(Nil), "29", "Foo(↑Integer ↓29)"),
    #(Ok(Nil), "(Integer <Foo(↑Integer ↓29)>) -> 29", ""),
    #(Ok(Nil), "Integer", ""),
  ])
}

pub fn deep_let_test() {
  let wrap = fn(node) { ir.let_("x", ir.integer(0), node) }
  let source = repeat_build(100, ir.variable("x"), wrap)
  let assert j.Done(analysis) = j.check(j.pure(), source)
  assert [] == j.all_errors(analysis)
}

pub fn deep_apply_test() {
  let wrap = fn(node) { ir.lambda("x", ir.apply(node, ir.variable("x"))) }
  let source = repeat_build(100, ir.builtin("int_absolute"), wrap)
  let assert j.Done(analysis) = j.check(j.pure(), source)
  assert [] == j.all_errors(analysis)
}

fn repeat_build(
  times: Int,
  node: ir.Node(a),
  wrap: fn(ir.Node(a)) -> ir.Node(a),
) -> ir.Node(a) {
  case times <= 0 {
    True -> node
    False -> repeat_build(times - 1, wrap(node), wrap)
  }
}
