import cloud/compute
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/vault
import gleam/erlang/process
import gleam/option.{None, Some}
import gleam/otp/actor
import touch_grass/harness/computer
import touch_grass/policy

fn start_terminal(box_id, context) {
  ephemeral.start(
    "terminal",
    box_id,
    context,
    helpers.hub(),
    policy.unrestricted(computer.effects()),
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
