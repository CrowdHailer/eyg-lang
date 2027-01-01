import eyg/interpreter/break
import eyg/interpreter/value as v
import eyg/sdk
import eyg/sdk/runtime
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/string
import loam/sandbox
import loam/system
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/role

fn session() {
  sdk.new("/project")
}

fn program(code) {
  let assert Ok(program) = sdk.parse(code)
  program
}

fn in(effect, sandbox) {
  let assert #(sandbox.Returned(value), sandbox) = sandbox.run(effect, sandbox)
  #(value, sandbox)
}

pub fn syntax_failure_test() {
  let assert Error(sdk.Failure(sdk.Syntax, _)) = sdk.parse("let x =")
}

pub fn check_returns_the_type_test() {
  let #(result, _) =
    in(sdk.check(session(), program("!int_add(1)")), sandbox.sandbox())
  let assert Ok("(Integer) -> Integer") = result
}

pub fn check_describes_every_error_test() {
  let program = program("let a = !int_add(1, \"\")\nmissing")
  let #(result, _) = in(sdk.check(session(), program), sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.Type, message)) = result
  assert string.contains(message, "missing")
  assert 2 <= list.length(string.split(message, "\n\n"))
}

pub fn evaluate_a_pure_program_test() {
  let work = sdk.evaluate(session(), program("!int_add(1, 2)"))
  let #(#(result, _), _) = in(work, sandbox.sandbox())
  let assert Ok(v.Integer(3)) = result
}

pub fn evaluate_rejects_effects_test() {
  let work = sdk.evaluate(session(), program("perform Now({})"))
  let #(#(result, _), _) = in(work, sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.Runtime, message)) = result
  assert string.contains(message, "Now")
}

pub fn run_uses_the_computer_it_is_given_test() {
  let code =
    "let _ = perform StandardOut(\"hi\")
match perform ReadFile({path: \"a.txt\", offset: 0, limit: 10}) {
  Ok(bytes) -> { !string_from_binary(bytes) }
  Error(_) -> { Error({}) }
}"
  let sandbox = sandbox.sandbox() |> sandbox.with_file("/project/a.txt", "yo")
  let #(#(result, _), sandbox) =
    in(
      sdk.run(session(), program(code)),
      sandbox |> sandbox.with_cwd("/project"),
    )
  let assert Ok(v.Tagged("Ok", v.String("yo"))) = result
  assert ["hi"] == sandbox.stdout
}

pub fn run_applies_the_policy_test() {
  let assert Ok(value) = {
    let code = "{now: (_) -> { Mock(7) }}"
    let #(#(result, _), _) =
      in(sdk.evaluate(session(), program(code)), sandbox.sandbox())
    result
  }
  let rules =
    policy.match_rules(computer.effects(), [#("Now", policy.PolicyField("now"))])
  let assert Ok(gates) = policy.decode_policy(rules, value)
  let context =
    runtime.Context("/project", Some(role.Role("clock", role.Green, gates)))
  let session = sdk.Session(..session(), context:)

  let #(#(result, _), _) =
    in(sdk.run(session, program("perform Now({})")), sandbox.sandbox())
  let assert Ok(v.Integer(7)) = result
  let #(#(result, _), _) =
    in(sdk.run(session, program("perform Flip({})")), sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.Runtime, _)) = result
  let #(result, _) =
    in(sdk.check(session, program("perform Flip({})")), sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.Type, _)) = result
}

pub fn a_program_without_end_runs_out_of_fuel_test() {
  let session = sdk.Session(..session(), fuel: 1000)
  let forever = program("!fix((self, n) -> { self(n) })(1)")
  let assert sdk.Finished(Error(sdk.Failure(sdk.OutOfFuel, _))) =
    sdk.start(session, forever)
}

pub fn fuel_is_not_refilled_by_an_effect_test() {
  let session = sdk.Session(..session(), fuel: 1000)
  let forever =
    program("!fix((self, n) -> { self(perform Now({})) })(perform Now({}))")
  let count = fn(_, _, _, acc) { system.Done(#(Ok(v.Integer(acc)), acc + 1)) }
  let work = sdk.drive(sdk.start(session, forever), session, count, 0)
  let #(#(result, _, count), _) = in(work, sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.OutOfFuel, _)) = result
  assert count > 1
}

pub fn handlers_answer_effects_in_order_test() {
  let code = "[perform Ask(1), perform Ask(2)]"
  let handler = fn(label, input, _location, acc) {
    case label, input {
      "Ask", v.Integer(i) -> system.Done(#(Ok(v.Integer(i * 10)), [i, ..acc]))
      _, _ -> sdk.unhandled(label, input, acc)
    }
  }
  let work =
    sdk.drive(sdk.start(session(), program(code)), session(), handler, [])
  let #(#(result, _, asked), _) = in(work, sandbox.sandbox())
  let assert Ok(v.LinkedList([v.Integer(10), v.Integer(20)])) = result
  assert [1, 2] == list.sort(asked, int.compare)
}

pub fn a_host_can_hold_a_paused_program_test() {
  let assert sdk.Performed("Ask", v.Integer(1), _, resume) =
    sdk.start(session(), program("!int_add(perform Ask(1), 1)"))
  let assert sdk.Finished(Ok(v.Integer(6))) = resume(Ok(v.Integer(5)))
  // Resuming does not use up the paused program.
  let assert sdk.Finished(Ok(v.Integer(9))) = resume(Ok(v.Integer(8)))
  let assert sdk.Finished(Error(sdk.Failure(sdk.Runtime, _))) =
    resume(Error(break.UnhandledEffect("Ask", v.Integer(1))))
}

pub fn call_a_returned_function_test() {
  let assert sdk.Finished(Ok(double)) =
    sdk.start(session(), program("(x) -> { !int_add(x, x) }"))
  let assert sdk.Finished(Ok(v.Integer(8))) =
    sdk.call(session(), double, [v.Integer(4)])
}

pub fn check_and_run_does_not_run_an_invalid_program_test() {
  let handler = fn(_, _, _, _) { panic as "performed an effect" }
  let code = "let _ = perform StandardOut(\"\") !int_add(1, \"\")"
  let work = sdk.check_and_run(session(), code, handler, Nil)
  let #(#(result, _, Nil), _) = in(work, sandbox.sandbox())
  let assert Error(sdk.Failure(sdk.Type, _)) = result
}

pub fn check_resolves_imports_from_the_program_file_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_files([
      #("/project/lib/one.eyg", "1"),
      #("/project/lib/main.eyg", "!int_add(1, import \"./one.eyg\")"),
    ])
  let work = {
    use loaded <- system.then(sdk.load(session(), "lib/main.eyg"))
    let assert Ok(program) = loaded
    use type_ <- system.then(sdk.check(session(), program))
    use #(value, _) <- system.map(sdk.evaluate(session(), program))
    #(type_, value)
  }
  let assert #(#(Ok("Integer"), Ok(v.Integer(2))), _) = in(work, sandbox)
}

pub fn record_values_compare_by_structure_test() {
  let assert sdk.Finished(Ok(value)) =
    sdk.start(session(), program("{b: 1, a: \"x\"}"))
  assert v.Record(dict.from_list([#("a", v.String("x")), #("b", v.Integer(1))]))
    == value
}

pub fn a_trace_with_a_continuation_is_short_test() {
  let code =
    "let run = (notes) -> {
  handle Note((note, resume) -> {
    resume({})([note, ..notes])
  }, (_) -> {
    let _ = perform Note(\"a\")
    {notes}
  })
}
run([])"
  let #(result, _) =
    in(sdk.evaluate(session(), program(code)), sandbox.sandbox())
  let assert #(Error(sdk.Failure(sdk.Runtime, message)), _) = result
  assert string.contains(message, "(resume)")
  assert string.length(message) < 1000
}
