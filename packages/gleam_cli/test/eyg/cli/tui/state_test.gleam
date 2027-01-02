import eyg/analysis/type_/isomorphic as t
import eyg/cli/helpers
import eyg/cli/internal/roles
import eyg/cli/runtime
import eyg/cli/shell
import eyg/cli/tui/app
import eyg/cli/tui/helpers as h
import eyg/cli/tui/state
import eyg/interpreter/value
import gleam/list
import gleam/option.{None, Some}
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
    shell.read_input(Some(input), h.user, h.execute_state())
    |> sandbox.run(sandbox.sandbox())
  let assert #(state, []) =
    h.init(scope, execution) |> h.paste("let result = test(deps) deps")
  assert [] == buffer.errors(state.shell.buffer)
  let assert #(state, []) = h.key(state, "enter")
  let assert [history.Entry(outcome:, ..)] = state.shell.history
  assert history.Success(Some(value.Integer(5))) == outcome
  let assert #(state, []) = h.paste(state, "result")
  assert Ok(t.List(t.Integer)) == buffer.target_type(state.shell.buffer)
}

pub fn initial_role_applies_before_shell_config_captures_scope_test() {
  use dirs, sandbox <- helpers.with_roles
  let state = h.execute_state()
  let assert #(sandbox.Returned(Ok(role)), _) =
    roles.load(roles.directory(dirs, None), "reader", state)
    |> sandbox.run(sandbox)
  let input =
    source.Code(
      "let secret = perform Env(\"SECRET\")
       {shell: (_) -> { let input = perform StandardIn({}) perform Break({}) }}",
    )
  let assert #(sandbox.Returned(Ok(#(scope, _))), _) =
    shell.read_input(Some(input), runtime.Context(..h.user, role:), state)
    |> sandbox.run(sandbox.with_env(sandbox, "SECRET", "private"))
  assert list.key_find(scope, "secret") == Ok(value.none())
  assert list.key_find(scope, "input")
    == Ok(value.error(value.String("standard_in denied by policy")))
}

pub fn exit_in_program_stops_run_test() {
  let #(state, effects) =
    h.init([], h.execute_state())
    |> h.with_code("let x = perform Sleep(200) let x = perform Exit(9) 10")
    |> h.key("enter")
  let assert [system.Wait(200, _resume)] = effects
  let message = state.EffectHandled(state.shell.counter - 1, value.unit())
  let #(state, effects) = app.update(state, app.ShellTask(message))
  assert [] == effects
  let assert [history.Entry(outcome, effects:, buffer: _)] = state.shell.history
  assert [#("Sleep", #(value.Integer(200), value.unit()))] == effects
  assert history.Aborted("Exited with status 9") == outcome
}

pub fn cancel_program_test() {
  let #(state, effects) =
    h.init([], h.execute_state())
    |> h.with_code("let x = perform Sleep(200) 10")
    |> h.key("enter")
  let assert [system.Wait(200, _resume)] = effects
  let #(state, effects) = h.key(state, "esc")
  assert [] == effects
  let assert [history.Entry(outcome, effects:, buffer: _)] = state.shell.history
  assert [] == effects
  assert history.Aborted("Cancelled") == outcome
}

pub fn cancel_standard_in_returns_error_to_program_test() {
  let #(state, effects) =
    h.init([], h.execute_state())
    |> h.with_code(
      "match perform StandardIn({}) {
        Ok(_) -> { \"unexpected input\" }
        Error(reason) -> { reason }
      }",
    )
    |> h.key("enter")
  assert [] == effects
  let assert state.FreeInput(_, state.ReplyStandardIn(..)) = state.shell.mode

  let #(state, effects) = h.key(state, "esc")
  assert [] == effects
  assert state.Navigating == state.shell.mode
  let assert [history.Entry(outcome:, effects:, ..)] = state.shell.history
  assert history.Success(Some(value.String("Cancelled"))) == outcome
  assert [
      #("StandardIn", #(value.unit(), value.error(value.String("Cancelled")))),
    ]
    == effects
}

pub fn edits_are_checked_before_returning_to_the_view_test() {
  let initial = h.init([], h.execute_state())
  let assert #(edited, []) = h.paste(initial, "42")
  assert Ok(t.Integer) == buffer.target_type(edited.shell.buffer)
  let assert #(undone, []) = h.key(edited, "z")
  let assert Some(_) = undone.shell.buffer.analysis
  assert buffer.source(initial.shell.buffer)
    == buffer.source(undone.shell.buffer)
  let assert #(redone, []) = h.key(undone, "Z")
  assert Ok(t.Integer) == buffer.target_type(redone.shell.buffer)
}
