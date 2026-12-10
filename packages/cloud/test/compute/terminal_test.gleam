import cloud/compute
import cloud/compute/terminal
import cloud/file_system
import cloud/helpers
import cloud/hub as local_hub
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import cloud/web
import eyg/ir/tree as ir
import gleam/erlang/process
import gleam/http
import gleam/list
import gleam/option.{Some}
import gleam/otp/actor
import gleam/string
import multiformats/cid/v1
import unixfs/mfs

pub fn can_use_effects_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )
  let code = "perform CWD({})"

  let assert Ok(seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = finished(worker)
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

// Test that a file can be read from the file system.
pub fn read_import_from_box_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Ok(stored) =
    storage.run(context, {
      let dir = mfs.Directory([])
      // TODO don't create list instead unixfs helper
      use dir <- mfs.then(mfs.make_directory_all(Some(dir), ["src"]))
      let assert Ok(dir) = dir
      use dir <- mfs.then(mfs.write(Some(dir), ["src", "number.eyg"], <<"4">>))
      let assert Ok(dir) = dir
      use dir <- mfs.then(
        mfs.write(Some(dir), ["src", "main.eyg"], <<"import \"./number.eyg\"">>),
      )
      let assert Ok(dir) = dir
      mfs.put(dir)
    })

  let assert Ok(box) = compute.create_unnamed_box(context, hub, stored.cid)
  let assert Ok(compute.Pointer(id: terminal_id, sequence:)) =
    compute.attach_terminal(context, box.entity_id)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )

  let code = "let x = import \"/src/main.eyg\"\n!int_add(x, 1)"

  let assert Ok(seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = finished(worker)
  assert status.head > seq
  assert !status.working
  let assert Ok([_attach, _submitted, commit]) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1

  // Box sequence should remain unchanged
  assert box.seq == merged
  assert terminals.Concluded(Ok("5")) == next
}

// Write and import file
// Test making a fetch
// Test timeout

pub fn optimistic_concurrency_check_failed_for_submission_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence: _) = attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )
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
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )
  let code = "}"
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let assert terminal.CodeError(message) = reason
  assert string.contains(message, "unexpected `}`")
}

pub fn submit_to_a_terminal_that_does_not_exist_test() {
  let context = helpers.context()
  let terminals = helpers.terminals()
  let assert Error(terminal.TerminalNotFound) =
    terminal.submit_code(terminals, context, "missing", 0, "3")
}

// Code that was running when its worker stopped, such as when the service stopped, has not finished.
pub fn submit_while_earlier_code_has_not_finished_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let event = data.CodeSubmitted(terminal_id:, base: 0, code: "1")
  let assert Ok(row) = storage.append_event(context, event, Some(sequence))

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )
  let assert Error(terminal.StillWorking) =
    process.call(worker, 5000, terminal.SubmitCode(_, row.seq, "2"))
}

pub fn subscribe_to_a_terminal_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let terminals = helpers.terminals()

  let updates = process.new_subject()
  let assert Ok(Nil) =
    terminal.subscribe(terminals, context, terminal_id, 0, updates)
  let assert Ok(#(attached, terminals.Attached(..))) =
    process.receive(updates, 1000)
  assert attached == sequence

  let assert Ok(submitted) =
    terminal.submit_code(terminals, context, terminal_id, sequence, "1")
  let assert Ok(#(sequence, terminals.CodeSubmitted(code: "1", ..))) =
    process.receive(updates, 1000)
  assert sequence == submitted
  let assert Ok(#(
    _,
    terminals.CheckpointCommitted(next: terminals.Concluded(Ok("1")), ..),
  )) = process.receive(updates, 1000)

  // A later subscriber is sent the events after its cursor.
  let later = process.new_subject()
  let assert Ok(Nil) =
    terminal.subscribe(terminals, context, terminal_id, submitted, later)
  let assert Ok(#(_, terminals.CheckpointCommitted(..))) =
    process.receive(later, 1000)
  let assert Error(Nil) = process.receive(later, 100)
}

pub fn fetch_from_a_terminal_test() {
  let context = helpers.context()
  let port = web.start()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )

  let code = web.get(port, "/hello")
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = finished(worker)
  assert !status.working
  let assert Ok([
    _,
    _,
    #(_, terminals.CheckpointCommitted(next: terminals.Fetch(request), ..)),
    #(_, terminals.Resumed(base: 0, response: Ok(response))),
    #(_, terminals.CheckpointCommitted(next: terminals.Concluded(Ok(body)), ..)),
  ]) = storage.terminal_history(context, terminal_id)
  assert http.Get == request.method
  assert "/hello" == request.path
  assert <<"/hello">> == response.body
  assert "/hello" == body
}

pub fn a_failed_request_is_a_value_for_the_code_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:, hub: helpers.hub()),
      context,
    )

  // Nothing listens on port 1.
  let code = web.get(1, "/")
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let _ = finished(worker)
  let assert Ok([
    _,
    _,
    _,
    #(_, terminals.Resumed(response: Error(recorded), ..)),
    #(
      _,
      terminals.CheckpointCommitted(next: terminals.Concluded(Ok(reason)), ..),
    ),
  ]) = storage.terminal_history(context, terminal_id)
  assert recorded == reason
}

pub fn halt_a_terminal_waiting_for_a_response_test() {
  let context = helpers.context()
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let terminals = helpers.terminals()

  let code = web.get(port, "/hold")
  let assert Ok(_) =
    terminal.submit_code(terminals, context, terminal_id, sequence, code)
  let assert Ok(release) = process.receive(arrived, 1000)
  let assert Ok(Nil) = terminal.halt(terminals, context, terminal_id)
  process.send(release, Nil)

  let assert Ok([
    _,
    _,
    #(_, terminals.CheckpointCommitted(next: terminals.Fetch(_), ..)),
    #(halted, terminals.Halted),
  ]) = storage.terminal_history(context, terminal_id)
  let assert Ok(_) =
    terminal.submit_code(terminals, context, terminal_id, halted, "1")
}

// Code that runs forever is halted.
pub fn halt_code_that_does_not_finish_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let terminals = helpers.terminals()

  let code = "let loop = !fix((loop, x) -> { loop(x) })\nloop({})"
  let assert Ok(_) =
    terminal.submit_code(terminals, context, terminal_id, sequence, code)
  let assert Ok(Nil) = terminal.halt(terminals, context, terminal_id)
  let assert Ok([_, _, #(halted, terminals.Halted)]) =
    storage.terminal_history(context, terminal_id)
  let assert Ok(_) =
    terminal.submit_code(terminals, context, terminal_id, halted, "1")
}

pub fn halt_a_terminal_that_is_not_running_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, ..) = attached_terminal(context)
  let terminals = helpers.terminals()

  let assert Ok(Nil) = terminal.halt(terminals, context, terminal_id)
  let assert Ok([_]) = storage.terminal_history(context, terminal_id)
}

// Code that stopped without finishing, such as when the service stopped, is halted so more code can be sent.
pub fn halt_code_that_did_not_finish_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let event = data.CodeSubmitted(terminal_id:, base: 0, code: "1")
  let assert Ok(_) = storage.append_event(context, event, Some(sequence))
  let terminals = helpers.terminals()

  let assert Ok(Nil) = terminal.halt(terminals, context, terminal_id)
  let assert Ok([_, _, #(halted, terminals.Halted)]) =
    storage.terminal_history(context, terminal_id)
  let assert Ok(_) =
    terminal.submit_code(terminals, context, terminal_id, halted, "1")
}

pub fn code_has_the_variables_of_earlier_code_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start(context, terminal_id)

  let assert #(cursor, Ok("")) =
    send(worker, context, terminal_id, sequence, "let x = 5")
  let assert #(cursor, Ok("6")) =
    send(worker, context, terminal_id, cursor, "!int_add(x, 1)")
  // Code that fails leaves the variables as they were.
  let assert #(cursor, Error(_)) =
    send(worker, context, terminal_id, cursor, "let x = 7\nperform Exit(1)")
  let assert #(cursor, Ok("5")) =
    send(worker, context, terminal_id, cursor, "x")
  // Code that does not type check with the variables is not run.
  let assert Error(terminal.CodeError(_)) =
    process.call(worker, 5000, terminal.SubmitCode(
      _,
      cursor,
      "!int_add(x, \"a\")",
    ))

  // A new worker runs the earlier code again for its variables.
  let worker = start(context, terminal_id)
  let assert #(_, Ok("5")) = send(worker, context, terminal_id, cursor, "x")
}

pub fn clear_the_variables_of_a_terminal_test() {
  let context = helpers.context()
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start(context, terminal_id)
  let assert #(cursor, Ok("")) =
    send(worker, context, terminal_id, sequence, "let x = 5")

  let assert Error(terminal.ConcurrencyCheckFailed(..)) =
    process.call(worker, 5000, terminal.Clear(_, sequence))
  let assert Ok(cleared) = process.call(worker, 5000, terminal.Clear(_, cursor))
  let assert Error(terminal.CodeError(_)) =
    process.call(worker, 5000, terminal.SubmitCode(_, cleared, "x"))

  // A new worker starts without the cleared variables.
  let terminals = helpers.terminals()
  let assert Error(terminal.CodeError(_)) =
    terminal.submit_code(terminals, context, terminal_id, cleared, "x")
}

pub fn earlier_requests_are_not_sent_again_test() {
  let context = helpers.context()
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start(context, terminal_id)

  let code = "let page = " <> web.get(port, "/hold")
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let assert Ok(release) = process.receive(arrived, 1000)
  process.send(release, Nil)
  let status = finished(worker)

  let worker = start(context, terminal_id)
  let assert #(_, Ok("/hold")) =
    send(worker, context, terminal_id, status.head, "page")
  let assert Error(Nil) = process.receive(arrived, 100)
}

const write_a =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read_a = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 100})"

pub fn read_and_write_files_from_a_terminal_test() {
  let context = helpers.context()
  let #(box_id, compute.Pointer(id: terminal_id, sequence:)) =
    box_terminal(context)
  let worker = start(context, terminal_id)
  let assert #(cursor, Ok("Ok(Binary(1 bytes): YQ==)")) =
    send(
      worker,
      context,
      terminal_id,
      sequence,
      "let _ = " <> write_a <> "\n" <> read_a,
    )
  // The box has the file the code wrote.
  let assert Ok([revision]) = storage.get_box_revisions(context, box_id)
  let assert Ok(#(root, <<>>)) = v1.from_string(revision.root)
  assert Ok(Ok(<<"a">>))
    == storage.run(context, file_system.read(root, "/a.txt"))

  // Later code reads the files as they are when it is sent.
  let assert Ok(_) = write(context, box_id, revision.seq, "a.txt", "b")
  let assert #(_, Ok("Ok(Binary(1 bytes): Yg==)")) =
    send(worker, context, terminal_id, cursor, read_a)
  let assert Ok(history) = storage.terminal_history(context, terminal_id)
  let assert [#(_, terminals.CodeSubmitted(base:, ..)), _] =
    list.drop(history, 3)
  assert base > revision.seq
}

pub fn earlier_code_reads_the_files_it_read_before_test() {
  let context = helpers.context()
  let #(box_id, compute.Pointer(id: terminal_id, sequence:)) =
    box_terminal(context)
  let worker = start(context, terminal_id)
  let assert #(cursor, Ok("Ok({})")) =
    send(worker, context, terminal_id, sequence, write_a)
  let assert #(cursor, Ok("")) =
    send(worker, context, terminal_id, cursor, "let x = " <> read_a)
  let assert Ok([revision]) = storage.get_box_revisions(context, box_id)
  let assert Ok(_) = write(context, box_id, revision.seq, "a.txt", "b")

  // A new worker runs the code that read the file again, against the files it read before.
  let worker = start(context, terminal_id)
  let assert #(_, Ok("Ok(Binary(1 bytes): YQ==)")) =
    send(worker, context, terminal_id, cursor, "x")
}

pub fn files_are_committed_when_code_fails_test() {
  let context = helpers.context()
  let #(box_id, compute.Pointer(id: terminal_id, sequence:)) =
    box_terminal(context)
  let worker = start(context, terminal_id)
  let code = "let _ = " <> write_a <> "\nperform Sleep(1)"
  let assert #(_, Error(_)) = send(worker, context, terminal_id, sequence, code)
  let assert Ok([_]) = storage.get_box_revisions(context, box_id)
}

pub fn rejected_changes_stop_the_code_before_its_request_test() {
  let context = helpers.context()
  let port = web.start()
  let #(box_id, compute.Pointer(id: terminal_id, sequence:)) =
    box_terminal(context)
  let worker = start(context, terminal_id)
  let invalid =
    "perform WriteFile({path: \"/main.eyg\", contents: !string_to_binary(\"import \\\"./missing.eyg\\\"\")})"
  let code = "let _ = " <> invalid <> "\n" <> web.get(port, "/")
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = finished(worker)
  assert !status.working
  let assert Ok([
    _,
    _,
    #(_, terminals.CheckpointRejected(reason:, next: terminals.Fetch(_), ..)),
  ]) = storage.terminal_history(context, terminal_id)
  assert string.starts_with(reason, "/main.eyg: ")
  assert Ok([]) == storage.get_box_revisions(context, box_id)
}

pub fn use_packages_pinned_to_a_release_test() {
  let context = helpers.context()
  let #(hub, module) = local_hub.start("five", ir.integer(5))
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start_with_hub(context, terminal_id, hub)
  let five = "@five:1:" <> v1.to_string(module)
  let code =
    "let f = (x) -> { !int_add(x, "
    <> five
    <> ") }\n!int_add("
    <> five
    <> ", 1)"
  let assert #(cursor, Ok("6")) =
    send(worker, context, terminal_id, sequence, code)

  // A new worker runs the earlier code that refers to the package again.
  let worker = start_with_hub(context, terminal_id, hub)
  let assert #(_, Ok("15")) =
    send(worker, context, terminal_id, cursor, "f(10)")
}

pub fn packages_must_be_pinned_to_a_release_test() {
  let context = helpers.context()
  let #(hub, module) = local_hub.start("five", ir.integer(5))
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start_with_hub(context, terminal_id, hub)
  let submit = fn(code) {
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  }
  let assert Error(terminal.CodeError(reason)) = submit("@five")
  assert string.ends_with(reason, " is not pinned to a version and module")
  let assert Error(terminal.CodeError(reason)) = submit("@five:1")
  assert string.ends_with(reason, " is not pinned to a version and module")
  // A release that was not published, or has another module, is not found.
  let assert Error(terminal.CodeError(_)) =
    submit("@six:1:" <> v1.to_string(module))
  let #(_, other) = local_hub.start("five", ir.integer(6))
  let assert Error(terminal.CodeError(_)) =
    submit("@five:1:" <> v1.to_string(other))
}

pub fn read_secrets_in_a_terminal_test() {
  let context = helpers.context()
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "s3cr3t")
  let compute.Pointer(id: terminal_id, sequence:) = attached_terminal(context)
  let worker = start(context, terminal_id)
  let assert #(cursor, Ok("Some(\"s3cr3t\")")) =
    send(worker, context, terminal_id, sequence, "perform Env(\"TOKEN\")")
  let assert #(_, Ok("None({})")) =
    send(worker, context, terminal_id, cursor, "perform Env(\"OTHER\")")
  // Reading a secret is not recorded.
  let assert Ok([
    #(_, terminals.Attached(..)),
    #(_, terminals.CodeSubmitted(..)),
    #(_, terminals.CheckpointCommitted(..)),
    #(_, terminals.CodeSubmitted(..)),
    #(_, terminals.CheckpointCommitted(..)),
  ]) = storage.terminal_history(context, terminal_id)
}

fn start(context, terminal_id) {
  start_with_hub(context, terminal_id, helpers.hub())
}

fn start_with_hub(context, terminal_id, hub) {
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:, hub:), context)
  worker
}

// Send code to the worker and wait for what it returns, with the terminal's cursor after it.
fn send(worker, context, terminal_id, cursor, code) {
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, cursor, code))
  let status = finished(worker)
  let assert Ok(history) = storage.terminal_history(context, terminal_id)
  let assert Ok(#(
    _,
    terminals.CheckpointCommitted(next: terminals.Concluded(outcome), ..),
  )) = list.last(history)
  #(status.head, outcome)
}

// Wait for the code running in the terminal to finish.
fn finished(worker) {
  let status = process.call(worker, 5000, terminal.GetStatus)
  case status.working {
    False -> status
    True -> {
      let updates = process.new_subject()
      let assert Ok(Nil) =
        process.call(worker, 5000, terminal.Subscribe(_, updates, status.head))
      wait_for_end(updates)
      process.call(worker, 5000, terminal.GetStatus)
    }
  }
}

fn wait_for_end(updates) {
  case process.receive(updates, 5000) {
    Ok(#(_, terminals.CheckpointCommitted(next: terminals.Concluded(_), ..)))
    | Ok(#(_, terminals.CheckpointRejected(..)))
    | Ok(#(_, terminals.Halted)) -> Nil
    Ok(_) -> wait_for_end(updates)
    Error(Nil) -> panic as "the code did not finish"
  }
}

fn attached_terminal(context) {
  box_terminal(context).1
}

fn box_terminal(context) {
  let assert Ok(box_id) = compute.create_named_box(context, "home")
  let assert Ok(head) = compute.attach_terminal(context, box_id)
  #(box_id, head)
}

// Write a file to the box, as a user does.
fn write(context, box_id, seq, file, contents) {
  compute.edit_file(
    context,
    helpers.hub(),
    compute.Pointer(box_id, seq),
    compute.write(_, [file], <<contents:utf8>>),
  )
}
