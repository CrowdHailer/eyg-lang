import cloud/compute
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/data/terminals
import gleam/erlang/process
import gleam/otp/actor
import gleam/string

pub fn can_use_effects_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context)
  let code = "perform CWD({})"

  let assert Ok(seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let status = process.call(worker, 5000, terminal.GetStatus)
  assert status.head > seq
  assert !status.working
  let assert Ok([_attach, _submitted, commit]) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1
  // TODO root should be none
  // There is no box sequence yet
  assert 0 == merged
  assert terminals.Concluded(Ok("Ok(\"/\")")) == next
}

pub fn optimistic_concurrency_check_failed_for_submission_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence: _) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context)
  let code = "3"
  let cursor = 1
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, cursor, code))
  let assert terminal.ConcurrencyCheckFailed(_, 1) = reason
}

pub fn parse_error_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context)
  let code = "}"
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let assert terminal.CodeError(message) = reason
  assert string.contains(message, "unexpected `}`")
}

fn attached_terminal(context) {
  let assert Ok(box_id) = compute.create_named_box(context, "home")
  let assert Ok(head) = compute.attach_terminal(context, box_id)
  head
}
