import cloud/beam/browser_files
import cloud/beam/driver
import cloud/compute/effects
import eyg/interpreter/cast
import eyg/interpreter/expression
import eyg/interpreter/value as v
import gleam/dict
import gleam/list
import touch_grass/source

// The privileged evaluator only loads the trusted modules. No box source or
// package registry is involved, even for imports inside function bodies.
pub fn local_modules_load_test() {
  let assert Ok(v.Record(fields)) = driver.load("../..")
  list.each(["start", "step", "close"], fn(name) {
    let assert Ok(v.Closure(..)) = dict.get(fields, name)
  })
}

fn evaluate(source_code) {
  let assert Ok(node) = source.parse(source_code, source.Inline)
  let assert Ok(function) = expression.execute(node, [])
  driver.call(function, [v.unit()], fn(label, input) {
    browser_files.perform("", label, input)
  })
}

pub fn host_operations_are_private_test() {
  assert evaluate("(_) -> { perform Exec({}) }")
    == Error("Unhandled browser driver effect Exec")
  assert evaluate("(_) -> { perform ReadFile({}) }")
    == Error("Unhandled browser driver effect ReadFile")
  assert evaluate("(_) -> { perform Fetch({}) }")
    == Error("Unhandled browser driver effect Fetch")
  list.each(
    [
      "Spawn",
      "DiscardTemporaryDirectory",
      "TemporaryDirectory",
    ],
    fn(name) {
      assert !list.any(effects.all(), fn(effect) { effect.name == name })
    },
  )
  // Public Process* effects address guest handles only. The trusted
  // evaluator never exposes its CDP process to the box.
  list.each(["ProcessRead", "ProcessWrite", "ProcessStop"], fn(name) {
    assert evaluate("(_) -> { perform " <> name <> "({}) }")
      == Error("Unhandled browser driver effect " <> name)
  })
  assert !list.any(effects.all(), fn(effect) { effect.name == "BrowserFile" })
}

pub fn screenshot_bytes_test() {
  let assert Ok(v.Tagged("Ok", file)) =
    evaluate("(_) -> { perform BrowserFile(Screenshot(\"AP8=\")) }")
  assert cast.field("content", cast.as_binary, file) == Ok(<<0, 255>>)
  let assert Ok(v.Tagged("Error", v.String(_))) =
    evaluate("(_) -> { perform BrowserFile(Screenshot(\"!invalid\")) }")
}
