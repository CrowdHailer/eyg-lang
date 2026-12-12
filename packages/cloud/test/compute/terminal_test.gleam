import cloud/compute
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/data/terminals
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/option.{None, Some}
import gleam/otp/actor
import gleam/string
import unixfs/mfs

pub fn can_use_effects_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert compute.Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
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
  assert None == merged
  assert terminals.Concluded(Ok("Ok(\"/\")")) == next
}

// Test that a file can be read from the file system.
pub fn read_import_from_box_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Ok(stored) =
    storage.run(context, {
      let dir = mfs.Directory([])
      // TODO don't create list instead unixfs helper
      use dir <- mfs.then(mfs.make_directory_all(dir, ["src"]))
      let assert Ok(dir) = dir
      use dir <- mfs.then(mfs.write(dir, ["src", "number.eyg"], <<"4">>))
      let assert Ok(dir) = dir
      use dir <- mfs.then(
        mfs.write(dir, ["src", "main.eyg"], <<"import \"./number.eyg\"">>),
      )
      let assert Ok(dir) = dir
      mfs.put(dir)
    })

  let assert Ok(box) = compute.create_unnamed_box(context, hub, stored.cid)
  let assert Ok(compute.Pointer(id: terminal_id, sequence: Some(sequence))) =
    compute.attach_terminal(context, box.entity_id)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)

  let code = "let x = import \"/src/main.eyg\"\n!int_add(x, 1)"

  let assert Ok(seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = process.call(worker, 5000, terminal.GetStatus)
  assert status.head > seq
  assert !status.working
  let assert Ok([_attach, _submitted, commit]) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1

  // Box sequence should remain unchanged
  assert Some(box.seq) == merged
  assert terminals.Concluded(Ok("5")) == next
}

pub fn write_files_and_directories_in_new_box_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert compute.Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code =
    "perform WriteFile({path: \"hello.txt\", contents: !string_to_binary(\"Merry Christmas\")})"

  let assert Ok(_seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let status = process.call(worker, 5000, terminal.GetStatus)
  let assert Ok([_attach, _submitted, commit]) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1

  // Box sequence should remain unchanged
  echo merged
  // assert box.seq == merged
  assert terminals.Concluded(Ok("Ok({})")) == next
}

pub fn fetching_makes_terminal_busy_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert compute.Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code =
    "
let request = {
  method: GET({}),
  scheme: HTTPS({}),
  host: \"example.com\",
  port: None({}),
  path: \"/\",
  query: None({}),
  headers: [],
  body: !string_to_binary(\"\")
}
perform Fetch(request)"
  let assert Ok(_seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let status = process.call(worker, 5000, terminal.GetStatus)
  let assert Ok([_attach, _submitted, commit]) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  assert True == status.working
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1
  assert merged == None
  // Note always submits an empty request
  let request =
    request.Request(http.Get, [], <<>>, http.Https, "localhost", None, "", None)
  assert terminals.Fetch(request) == next
  // The commit.0 is the sequence number of the terminal
  let assert Error(terminal.Busy) =
    process.call(worker, 5000, terminal.SubmitCode(_, commit.0, "3"))
  process.sleep(2000)
  Nil
}

// write invalid EYG
// Write and import file
// Test making a fetch
// Test timeout

pub fn optimistic_concurrency_check_failed_for_submission_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let compute.Pointer(id: terminal_id, sequence: _) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code = "3"
  let cursor = 1
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, cursor, code))
  let assert terminal.ConcurrencyCheckFailed(_, 1) = reason
}

pub fn parse_error_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert compute.Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code = "}"
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let assert terminal.SyntaxError(message) = reason
  assert string.contains(message, "unexpected `}`")
}

fn attached_terminal(context) {
  let assert Ok(box_id) = compute.create_named_box(context, "home")
  let assert Ok(head) = compute.attach_terminal(context, box_id)
  head
}
