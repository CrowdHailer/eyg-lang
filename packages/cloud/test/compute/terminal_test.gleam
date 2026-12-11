import cloud/compute
import cloud/compute/terminal
import cloud/helpers
import gleam/erlang/process
import gleam/otp/actor

// How do we check a call

pub fn optimistic_concurrency_check_failed_for_submission_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence: _) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context)
  let code = ""
  let cursor = 1
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, cursor, code))
  let assert terminal.ConcurrencyCheckFailed(_, 1) = reason
}

fn attached_terminal(context) {
  let assert Ok(box_id) = compute.create_named_box(context, "home")
  let assert Ok(head) = compute.attach_terminal(context, box_id)
  head
}
