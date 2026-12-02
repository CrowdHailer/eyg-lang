import gleam/list
import gleeunit/should
import showcase/gate
import showcase/inspect
import showcase/model

fn rules(label) {
  model.rule_of(model.init(0, model.Home), label)
}

fn example(name) {
  let assert Ok(code) = list.key_find(model.example_programs, name)
  code
}

pub fn every_example_inspects_test() {
  list.each(model.example_programs, fn(entry) {
    let assert Ok(report) = inspect.inspect(entry.1)
    report.problems |> should.equal([])
  })
}

pub fn example_effects_test() {
  let assert Ok(report) = inspect.inspect(example("notes"))
  list.map(report.effects, fn(e) { e.label })
  |> should.equal(["ReadFile", "WriteFile", "StandardOut"])
  let assert Ok(report) = inspect.inspect(example("pure"))
  report.effects |> should.equal([])
}

pub fn every_example_runs_test() {
  list.each(model.example_programs, fn(entry) {
    let trace = gate.run(entry.1, rules)
    case trace.outcome {
      gate.Returned(_) -> Nil
      _ -> panic as entry.0
    }
  })
}

pub fn denied_env_is_handled_test() {
  let trace = gate.run(example("token"), rules)
  trace.outcome |> should.equal(gate.Returned("0"))
  let assert [first, ..] = trace.steps
  first.rule |> should.equal(model.Deny)
  first.reply |> should.equal("None({})")
}

pub fn dice_test() {
  let trace = gate.run(example("dice"), rules)
  list.length(trace.steps) |> should.equal(3)
  // Random answers 3 then 4 in the showcase, so the dice are 4 and 5.
  trace.printed |> should.equal(["9"])
}
