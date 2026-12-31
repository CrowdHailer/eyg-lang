//// CLI-only, higher-order effect. The callbacks run under their own closed
//// effect rows; in particular they don't inherit the caller's handlers.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/isomorphic as t
import touch_grass/fetch
import touch_grass/file_system/read_file
import touch_grass/sleep

pub const label = "StartInteractive"

pub fn with_interactive(context: infer.Context) -> infer.Context {
  let #(state, bindings) = binding.mono(context.level, context.bindings)
  let #(action, bindings) = binding.mono(context.level, bindings)
  infer.with_effect(
    infer.Context(..context, bindings:),
    label,
    lift(state, action),
    t.result(state, t.String),
  )
}

fn terminal_inputs() {
  let size = t.record([#("rows", t.Integer), #("columns", t.Integer)])
  [
    #("NextKey", #(t.unit, t.String)),
    #("NextResize", #(t.unit, size)),
  ]
}

const draw = #("Draw", #(t.List(t.String), t.unit))

/// Editor completions, including the locally handled effects.
pub fn hints() {
  let state = t.Var(0)
  [
    #(label, #(lift(state, t.Var(1)), t.result(state, t.String))),
    draw,
    ..terminal_inputs()
  ]
}

fn lift(state, action) {
  let effects =
    infer.pure()
    |> infer.with_effects([
      #(sleep.label, #(sleep.lift(), sleep.lower())),
      #(fetch.label, #(fetch.lift(), fetch.lower())),
      #(read_file.label, #(read_file.lift(), read_file.lower())),
      ..terminal_inputs()
    ])
  let output = infer.with_effects(infer.pure(), [draw])
  let task =
    t.record([#("id", t.String), #("run", t.Fun(t.unit, effects.eff, action))])
  let plan = [#("state", state), #("tasks", t.List(task))]
  let update = t.Fun(state, t.Empty, t.Fun(action, output.eff, t.record(plan)))
  t.record([#("update", update), ..plan])
}
