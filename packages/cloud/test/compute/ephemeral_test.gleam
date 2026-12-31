import cloud/compute
import cloud/compute/box
import cloud/compute/effects
import cloud/compute/ephemeral
import cloud/compute/execute
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/vault
import cloud/wasm_fixture
import eyg/hub/cache
import gleam/dict
import gleam/erlang/process
import gleam/option.{None, Some}
import gleam/otp/actor
import simplifile
import touch_grass/policy
import unixfs/mfs

fn start_terminal(box_id, context) {
  ephemeral.start(
    "terminal",
    box_id,
    context,
    helpers.hub(),
    policy.unrestricted(effects.all()),
  )
}

pub fn submissions_check_against_the_last_successful_scope_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let assert Ok(actor.Started(data: worker, ..)) =
    start_terminal(box.id, context)
  let submit = fn(code) {
    process.call(worker, 5000, ephemeral.SubmitCode(_, 0, code))
  }

  let assert Ok(_) = submit("let n = 4\nlet add = (x) -> { !int_add(x, n) }")
  let assert Ok(_) = submit("let total = add(1)")
  let assert Error(terminal.TypeErrors(_)) = submit("!string_to_binary(total)")
  let assert Ok(_) = submit("!int_add(total, 2)")
}

pub fn read_secrets_in_a_terminal_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "s3cr3t")
  let run = fn(context, code) {
    let assert Ok(actor.Started(data: worker, ..)) =
      start_terminal(box.id, context)

    let assert Ok(_) =
      process.call(worker, 5000, ephemeral.SubmitCode(_, 0, code))
    let assert [ephemeral.Turn(outcome: Some(outcome), ..)] =
      process.call(worker, 5000, ephemeral.GetTurns(_, 0))
    outcome
  }
  assert Ok("Some(\"s3cr3t\")") == run(context, "perform Env(\"TOKEN\")")
  assert Ok("None({})") == run(context, "perform Env(\"OTHER\")")

  // A secret sealed with another key stops the code.
  let other = storage.Context(..context, vault: vault.key("another key"))
  assert Ok("None({})") == run(other, "perform Env(\"TOKEN\")")
}

pub fn wait_reports_the_completed_turn_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let assert Ok(actor.Started(data: worker, ..)) =
    start_terminal(box.id, context)
  assert None == process.call(worker, 1000, ephemeral.Wait)
  let code = "let _ = perform Sleep(50)\n4"
  let assert Ok(_) =
    process.call(worker, 1000, ephemeral.SubmitCode(_, 0, code))
  let completed = Some(ephemeral.Turn(code, Some(Ok("4"))))
  assert completed == process.call(worker, 1000, ephemeral.Wait)
  assert completed == process.call(worker, 1000, ephemeral.Wait)

  let code = "perform Sleep(5000)"
  let assert Ok(_) =
    process.call(worker, 1000, ephemeral.SubmitCode(_, 0, code))
  let waiting = process.new_subject()
  process.send(worker, ephemeral.Wait(waiting))
  let _ = process.call(worker, 1000, ephemeral.Halt)
  assert Ok(Some(ephemeral.Turn(code, Some(Error("halted")))))
    == process.receive(waiting, 1000)
}

pub fn only_the_current_idle_timeout_stops_the_terminal_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let assert Ok(actor.Started(pid:, data: worker)) =
    start_terminal(box.id, context)
  let assert Ok(_) =
    process.call(worker, 1000, ephemeral.SubmitCode(
      _,
      0,
      "perform Sleep(60000)",
    ))
  process.send(worker, ephemeral.IdleTimeout(0))
  assert process.call(worker, 1000, ephemeral.GetStatus).working

  let _ = process.call(worker, 1000, ephemeral.Halt)
  process.send(worker, ephemeral.IdleTimeout(0))
  assert !process.call(worker, 1000, ephemeral.GetStatus).working

  let monitor = process.monitor(pid)
  let selector =
    process.new_selector()
    |> process.select_specific_monitor(monitor, fn(down) { down })
  process.send(worker, ephemeral.IdleTimeout(1))
  assert process.selector_receive(selector, 1000)
    == Ok(process.ProcessDown(monitor, pid, process.Normal))
}

// Files a module writes are checked by the same policy as EYG code.
pub fn wasi_exec_is_checked_by_policy_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let box_id = wasm_fixture.box(context, "/skills")
  let state =
    execute.State(
      origin: hub,
      cache: cache.ready(),
      secrets: dict.new(),
      blobs: context.blobs,
    )
  let assert Ok(#(policy, _)) = execute.default_policy(state)
  let assert Ok(actor.Started(data: worker, ..)) =
    ephemeral.start("terminal", box_id, context, hub, policy)

  let run = fn(directory) {
    let code = "let result = " <> wasm_fixture.run_echo(directory, "") <> "
match result {
  Ok(output) -> { \"ran\" }
  Error(reason) -> { reason }
}"
    let assert Ok(_) =
      process.call(worker, 5000, ephemeral.SubmitCode(_, 0, code))
    let assert Some(ephemeral.Turn(outcome: Some(outcome), ..)) =
      process.call(worker, 5000, ephemeral.Wait)
    outcome
  }
  let out = fn(directory) {
    let assert Ok(path) = mfs.path(directory <> "/out.txt")
    let assert Ok(#(_, _, root)) = box.head(context, box_id)
    let assert Ok(result) = storage.run(context, mfs.read(root, path))
    result
  }

  // The guest receives the permission error, ignores it and exits with 3.
  assert Ok("ran") == run("/skills")
  assert Error(simplifile.Enoent) == out("/skills")
  assert Ok("ran") == run("/")
  assert Ok(<<"written by wasm">>) == out("")
}
