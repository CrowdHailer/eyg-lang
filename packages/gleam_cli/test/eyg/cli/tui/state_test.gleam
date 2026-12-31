import etui/backend
import eyg/analysis/type_/isomorphic as t
import eyg/cli/shell
import eyg/cli/tui/helpers as h
import eyg/cli/tui/state
import eyg/interpreter/value
import gleam/option.{Some}
import loam/sandbox
import loam/system
import morph/buffer
import morph/repl/history
import touch_grass/source

pub fn shell_break_with_a_recursive_closure_in_scope_test() {
  let input =
    source.Code(
      "let items = [5]
      let test = !fix((self, n) -> {
        match !int_compare(n, 0) {
          Eq(_) -> { items }
          | (_) -> { self(!int_subtract(n, 1)) }
        }
      })
      {shell: (_) -> { let deps = 5 perform Break({}) }}",
    )
  let assert #(sandbox.Returned(Ok(#(scope, execution))), _) =
    shell.read_input(Some(input), h.execute_state())
    |> sandbox.run(sandbox.sandbox())
  let assert #(state, []) =
    state.init(scope, execution) |> h.paste("let result = test(deps) deps")
  assert [] == buffer.errors(state.buffer)
  let assert #(state, []) = h.key(state, "enter")
  let assert [history.Entry(outcome:, ..)] = state.history
  assert history.Success(Some(value.Integer(5))) == outcome
  let assert #(state, []) = h.paste(state, "result")
  assert Ok(t.List(t.Integer)) == buffer.target_type(state.buffer)
}

pub fn exit_in_program_stops_run_test() {
  let #(state, effects) =
    state.init([], h.execute_state())
    |> h.with_code("let x = perform Sleep(200) let x = perform Exit(9) 10")
    |> state.update(state.Input(backend.KeyPress("enter")))
  let assert [system.Wait(200, _resume)] = effects
  let message = state.Task(state.EffectHandled(state.counter - 1, value.unit()))
  let #(state, effects) = state.update(state, message)
  assert [] == effects
  let assert [history.Entry(outcome, effects:, buffer: _)] = state.history
  assert [#("Sleep", #(value.Integer(200), value.unit()))] == effects
  assert history.Aborted("Exited with status 9") == outcome
}

pub fn interactive_call_suspends_the_shell_and_returns_its_state_test() {
  let assert #(shell, [system.Interactive(_, resume)]) =
    state.init([], h.execute_state())
    |> h.with_code(
      "let key = {id: \"key\", run: (_) -> { perform NextKey({}) }}
      let update = (s, k) -> { {state: !int_add(s, !string_length(k)), tasks: []} }
      match perform StartInteractive({state: 0, tasks: [key], update}) {
        Ok(n) -> { !int_add(n, 1) }
        Error(_) -> { 0 }
      }",
    )
    |> h.key("enter")
  assert shell.history == []
  let assert state.Running(state.Handling(_, "StartInteractive", _), ..) =
    shell.mode
  let assert system.Done(reply) = resume(Ok(value.Integer(7)))
  let assert #(shell, []) = state.update(shell, state.Task(reply))
  let assert [history.Entry(outcome:, ..)] = shell.history
  assert history.Success(Some(value.Integer(8))) == outcome
  assert shell.mode == state.Navigating
}

pub fn cancel_program_test() {
  let #(state, effects) =
    state.init([], h.execute_state())
    |> h.with_code("let x = perform Sleep(200) 10")
    |> state.update(state.Input(backend.KeyPress("enter")))
  let assert [system.Wait(200, _resume)] = effects
  let message = state.Input(backend.KeyPress("esc"))
  let #(state, effects) = state.update(state, message)
  assert [] == effects
  let assert [history.Entry(outcome, effects:, buffer: _)] = state.history
  assert [] == effects
  assert history.Aborted("Cancelled") == outcome
}

pub fn cancel_standard_in_returns_error_to_program_test() {
  let #(state, effects) =
    state.init([], h.execute_state())
    |> h.with_code(
      "match perform StandardIn({}) {
        Ok(_) -> { \"unexpected input\" }
        Error(reason) -> { reason }
      }",
    )
    |> state.update(state.Input(backend.KeyPress("enter")))
  assert [] == effects
  let assert state.FreeInput(_, state.ReplyStandardIn(..)) = state.mode

  let #(state, effects) =
    state.update(state, state.Input(backend.KeyPress("esc")))
  assert [] == effects
  assert state.Navigating == state.mode
  let assert [history.Entry(outcome:, effects:, ..)] = state.history
  assert history.Success(Some(value.String("Cancelled"))) == outcome
  assert [
      #("StandardIn", #(value.unit(), value.error(value.String("Cancelled")))),
    ]
    == effects
}

pub fn edits_are_checked_before_returning_to_the_view_test() {
  let initial = state.init([], h.execute_state())
  let assert #(edited, []) =
    state.update(initial, state.Input(backend.Paste("42")))
  assert Ok(t.Integer) == buffer.target_type(edited.buffer)
  let assert #(undone, []) = h.key(edited, "z")
  let assert Some(_) = undone.buffer.analysis
  assert buffer.source(initial.buffer) == buffer.source(undone.buffer)
  let assert #(redone, []) = h.key(undone, "Z")
  assert Ok(t.Integer) == buffer.target_type(redone.buffer)
}
