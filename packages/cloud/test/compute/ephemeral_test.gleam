import cloud/compute
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/helpers
import gleam/erlang/process
import gleam/otp/actor

pub fn submissions_check_against_the_last_successful_scope_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let assert Ok(actor.Started(data: worker, ..)) =
    ephemeral.start("terminal", box.id, context, helpers.hub())
  let submit = fn(code) {
    process.call(worker, 5000, ephemeral.SubmitCode(_, 0, code))
  }

  let assert Ok(_) = submit("let n = 4\nlet add = (x) -> { !int_add(x, n) }")
  let assert Ok(_) = submit("let total = add(1)")
  let assert Error(terminal.TypeErrors(_)) = submit("!string_to_binary(total)")
  let assert Ok(_) = submit("!int_add(total, 2)")
}
