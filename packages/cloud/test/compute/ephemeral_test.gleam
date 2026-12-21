import cloud/compute
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/execute
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/vault
import eyg/hub/cache
import gleam/dict
import gleam/erlang/process
import gleam/option.{None, Some}
import gleam/otp/actor
import multiformats/cid/v1
import simplifile
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/source
import unixfs/mfs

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

// Files a module writes are checked by the same policy as EYG code.
pub fn run_wasm_is_checked_by_policy_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Ok(module) = simplifile.read_bits("test/fixtures/echo.wat")
  let assert Ok(bin) = mfs.path("/bin/echo.wat")
  let assert Ok(skills) = mfs.path("/skills")
  let assert Ok(stored) =
    storage.run(context, {
      let dir = mfs.Directory([])
      use dir <- mfs.then(mfs.make_directory_all(dir, skills))
      let assert Ok(dir) = dir
      use dir <- mfs.then(mfs.make_directory_all(dir, mfs.parent(bin)))
      let assert Ok(dir) = dir
      use dir <- mfs.then(mfs.write(dir, bin, module))
      let assert Ok(dir) = dir
      mfs.put(dir)
    })
  let assert Ok(row) = compute.create_unnamed_box(context, hub, stored.cid)

  let assert Ok(code) = simplifile.read("policy.eyg")
  let state =
    execute.State(
      origin: hub,
      cache: cache.ready(),
      secrets: dict.new(),
      blobs: context.blobs,
    )
  let #(policy, _state) =
    execute.load_policy(
      code,
      source.Host("policy.eyg"),
      state,
      computer.policy_spec(),
    )
  let assert Ok(policy) = policy
  let assert Ok(actor.Started(data: worker, ..)) =
    ephemeral.start("terminal", row.entity_id, context, hub, policy)

  let cid = v1.to_string(mfs.identify(mfs.File(module)).cid)
  let run = fn(directory) {
    let code = "match perform RunWasm({
  module: \"" <> cid <> "\",
  arguments: [],
  directory: \"" <> directory <> "\",
  stdin: !string_to_binary(\"\")
}) {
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
    let assert Ok(#(_, _, root)) = box.head(context, row.entity_id)
    let assert Ok(result) = storage.run(context, mfs.read(root, path))
    result
  }

  assert Ok("Writing to /skills is denied by policy") == run("/skills")
  assert Error(simplifile.Enoent) == out("/skills")
  assert Ok("ran") == run("/")
  assert Ok(<<"written by wasm">>) == out("")
}
