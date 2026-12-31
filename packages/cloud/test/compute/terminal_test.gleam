import cloud/compute
import cloud/compute/box.{Pointer} as _
import cloud/compute/terminal
import cloud/helpers
import cloud/storage
import cloud/storage/data/box
import cloud/storage/data/terminals
import cloud/wasm_fixture
import envoy
import gleam/bytes_tree
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
import gleam/string
import mist
import pog
import reki
import simplifile
import unixfs/mfs

pub fn can_use_effects_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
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
  let assert Ok(src) = mfs.path("/src/lib")
  let assert Ok(number) = mfs.path("/src/number.eyg")
  let assert Ok(main) = mfs.path("/src/lib/main.eyg")
  let assert Ok(stored) =
    storage.run(context, {
      let dir = mfs.Directory([])
      use dir <- mfs.then(mfs.make_directory_all(dir, src))
      let assert Ok(dir) = dir
      use dir <- mfs.then(mfs.write(dir, number, <<"4">>))
      let assert Ok(dir) = dir
      use dir <- mfs.then(
        mfs.write(dir, main, <<"import \".././number.eyg\"">>),
      )
      let assert Ok(dir) = dir
      mfs.put(dir)
    })

  let assert Ok(box) = compute.create_unnamed_box(context, hub, stored.cid)
  let assert Ok(Pointer(id: terminal_id, sequence: Some(sequence))) =
    compute.attach_terminal(context, box.entity_id)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)

  let code = "let x = import \"/src/lib//main.eyg\"\n!int_add(x, 1)"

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
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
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

pub fn write_above_root_returns_an_effect_error_test() {
  let context = helpers.context()
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:),
      context,
      helpers.hub(),
    )
  let code =
    "perform WriteFile({path: \"../hello.txt\", contents: !string_to_binary(\"hello\")})"

  let assert Ok(seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = process.call(worker, 5000, terminal.GetStatus)
  assert status.head > seq
  assert !status.working
  let assert Ok([_, _, #(_, commit)]) =
    storage.terminal_history(context, terminal_id)
  assert commit
    == terminals.CheckpointCommitted(
      root: None,
      merged: None,
      next: terminals.Concluded(Ok("Error(\"Invalid argument\")")),
    )
}

pub fn halt_sleep_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code = "perform Sleep(5000)"

  let assert Ok(_seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let status = process.call(worker, 5000, terminal.GetStatus)
  let assert Ok([_attach, _submitted, commit] as history) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  assert status.working
  let assert Ok(current) = terminal.replay(history)
  assert current.1 == #(status.head, True)
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1
  assert None == merged

  assert terminals.Pending(terminals.Sleep(5000)) == next
  let status = process.call(worker, 5000, terminal.Halt)
  assert !status.working
  let assert Ok([_attach, _submitted, _commit, halt]) =
    storage.terminal_history(context, terminal_id)
  assert terminals.Halted == halt.1
  assert halt.0 == status.head
}

pub fn sleep_records_completion_before_resuming_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code = "perform Sleep(1)"

  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = await_idle(worker, 200)
  let assert Ok([
    _attach,
    _submitted,
    #(
      _,
      terminals.CheckpointCommitted(_, _, terminals.Pending(terminals.Sleep(1))),
    ),
    #(_, terminals.Completed(None, terminals.Slept)),
    #(head, terminals.CheckpointCommitted(_, _, terminals.Concluded(Ok("{}")))),
  ]) = storage.terminal_history(context, terminal_id)
  assert status.head == head
}

pub fn fetching_makes_terminal_busy_until_resumed_write_commits_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let port = process.new_subject()
  let pending = process.new_subject()
  let assert Ok(server) =
    mist.new(fn(_) {
      let Nil = process.call(pending, 5000, fn(reply) { reply })
      response.new(200) |> response.set_body(mist.Bytes(bytes_tree.new()))
    })
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(port) = process.receive(port, 2000)
  let code = "
let request = {
  method: GET({}),
  scheme: HTTP({}),
  host: \"127.0.0.1\",
  port: Some(" <> int.to_string(port) <> "),
  path: \"/\",
  query: None({}),
  headers: [],
  body: !string_to_binary(\"\")
}
let _ = perform Fetch(request)
perform WriteFile({path: \"result.txt\", contents: !string_to_binary(\"done\")})"
  let assert Ok(_seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let status = process.call(worker, 5000, terminal.GetStatus)
  let assert Ok([_attach, _submitted, commit] as history) =
    storage.terminal_history(context, terminal_id)
  assert status.head == commit.0
  assert True == status.working
  let assert Ok(current) = terminal.replay(history)
  assert current.1 == #(status.head, True)
  let assert terminals.CheckpointCommitted(root: _, merged:, next:) = commit.1
  assert merged == None
  let assert terminals.Pending(terminals.Fetch(..)) = next
  // The commit.0 is the sequence number of the terminal
  let assert Error(terminal.Busy) =
    process.call(worker, 5000, terminal.SubmitCode(_, commit.0, "3"))
  let assert Ok(reply) = process.receive(pending, 2000)
  process.send(reply, Nil)
  let status = await_idle(worker, 200)
  let assert Ok([
    _,
    _,
    _,
    #(_, terminals.Completed(None, terminals.Fetched(Ok(_)))),
    final,
  ]) = storage.terminal_history(context, terminal_id)
  assert status.head == final.0
  let assert terminals.CheckpointCommitted(
    Some(cid),
    Some(_),
    terminals.Concluded(Ok(_)),
  ) = final.1
  let assert Ok(root) = storage.run(context, mfs.get(cid))
  let assert Ok(path) = mfs.path("result.txt")
  assert storage.run(context, mfs.read(root, path)) == Ok(Ok(<<"done">>))
  process.unlink(server.pid)
  process.send_abnormal_exit(server.pid, atom.create("shutdown"))
}

fn await_idle(worker, attempts) {
  let status = process.call(worker, 5000, terminal.GetStatus)
  case status.working {
    False -> status
    True -> {
      assert attempts > 0
      process.sleep(10)
      await_idle(worker, attempts - 1)
    }
  }
}

// write invalid EYG
// Write and import file
// Test making a fetch
// Test timeout

pub fn optimistic_concurrency_check_failed_for_submission_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let Pointer(id: terminal_id, sequence: _) = attached_terminal(context)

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
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)

  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)
  let code = "}"
  let assert Error(reason) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let assert terminal.SyntaxError(message) = reason
  assert string.contains(message, "unexpected `}`")
}

pub fn submit_to_a_terminal_that_does_not_exist_test() {
  let context = helpers.context()
  let registry = reki.new()
  let assert Ok(_) = reki.start(registry)
  let assert Error(_) =
    terminal.submit_code(registry, context, helpers.hub(), "missing", 0, "3")
}

pub fn read_secrets_in_a_terminal_test() {
  let context = helpers.context()
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "s3cr3t")
  let assert Pointer(id: terminal_id, sequence: Some(sequence)) =
    attached_terminal(context)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(
      terminal.InitArgs(terminal_id:),
      context,
      helpers.hub(),
    )
  let code = "perform Env(\"TOKEN\")"
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  // GetStatus forces current processing to finish.
  let _ = process.call(worker, 5000, terminal.GetStatus)
  // Reading a secret is not recorded.
  let assert Ok([_, _, #(_, terminals.CheckpointCommitted(next:, ..))]) =
    storage.terminal_history(context, terminal_id)
  assert terminals.Concluded(Ok("Some(\"s3cr3t\")")) == next
}

fn attached_terminal(context) {
  let assert Ok(box.Box(id:, ..)) = compute.create_named_box(context, "home")
  let assert Ok(head) = compute.attach_terminal(context, id)
  head
}

// A terminal is the owner's, its modules may write anywhere in the box.
pub fn wasi_exec_writes_to_the_box_test() {
  let context = helpers.context()
  let hub = helpers.hub()
  let box_id = wasm_fixture.box(context, "/project")
  let assert Ok(Pointer(id: terminal_id, sequence: Some(sequence))) =
    compute.attach_terminal(context, box_id)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(terminal_id:), context, hub)

  let code = "let result = " <> wasm_fixture.run_echo("/project", "hi") <> "
match result {
  Ok(output) -> { output.exit }
  Error(reason) -> { 0 }
}"
  let assert Ok(_seq) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let _status = process.call(worker, 5000, terminal.GetStatus)
  let assert Ok([_, _, #(_, commit)]) =
    storage.terminal_history(context, terminal_id)
  let assert terminals.CheckpointCommitted(root: Some(root), next:, ..) = commit
  assert terminals.Concluded(Ok("3")) == next
  let assert Ok(out) = mfs.path("/project/out.txt")
  let assert Ok(Ok(contents)) =
    storage.run(context, {
      use root <- mfs.then(mfs.get(root))
      mfs.read(root, out)
    })
  assert contents == <<"written by wasm">>
}

// Checkpoints identify browser work but contain no request, page or file data.
pub fn browser_checkpoints_record_only_markers_test() {
  case envoy.get("EYG_CHROMIUM") {
    Error(_) -> Nil
    Ok(_) -> {
      let context = helpers.context()
      let assert Pointer(id:, sequence: Some(sequence)) =
        attached_terminal(context)
      let assert Ok(actor.Started(data: worker, ..)) =
        terminal.start_worker(terminal.InitArgs(id), context, helpers.hub())
      let code =
        "match perform Browser(PageInfo({})) {
          Ok(page) -> { page.tab }
          Error(_) -> { 0 }
        }"
      let assert Ok(_) =
        process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
      let status = await_idle(worker, 1800)
      let assert Ok(
        [
          _attach,
          _submitted,
          #(
            _,
            terminals.CheckpointCommitted(
              _,
              _,
              terminals.Pending(terminals.SessionCommand(None)),
            ),
          ),
          #(
            _,
            terminals.Completed(
              None,
              terminals.SessionResult(Error("Box session closed")),
            ),
          ),
          #(
            head,
            terminals.CheckpointCommitted(_, _, terminals.Concluded(Ok("1"))),
          ),
        ] as history,
      ) = storage.terminal_history(context, id)
      assert status == terminal.Status(False, head)
      let assert Ok(#(_, #(last, working))) = terminal.replay(history)
      assert last == head
      assert !working
      Nil
    }
  }
}

pub fn screen_terminal_test() {
  case
    envoy.get("EYG_BROWSER_FIXTURE"),
    envoy.get("EYG_SCREEN_CAPTURE"),
    envoy.get("EYG_SCREEN_INPUT")
  {
    Ok("1"), Ok("1"), Ok("1") -> screen_terminal()
    _, _, _ -> Nil
  }
}

fn screen_terminal() {
  let context = helpers.context()
  let assert Pointer(id:, sequence: Some(sequence)) = attached_terminal(context)
  let assert Ok(actor.Started(data: worker, ..)) =
    terminal.start_worker(terminal.InitArgs(id), context, helpers.hub())
  let code =
    "
    let _ = perform Browser(Navigate(\"http://1.1.1.1/\"))
    let _ = perform Browser(Evaluate(\"customer.style='position:fixed;left:10px;top:80px;width:250px;height:100px'\"))
    let _ = perform Sleep(250)
    let width = match perform Screen(Capture({})) {
      Ok(frame) -> { !int_to_string(frame.width) }
      Error(reason) -> { reason }
    }
    let _ = perform Screen(Click({x: 90, y: 220}))
    let _ = perform Screen(Type(\"Box\"))
    let _ = perform Sleep(250)
    match perform Browser(Evaluate(\"customer.value\")) {
      Ok(page) -> { !string_append(width, !string_append(\" \", page.text)) }
      Error(reason) -> { reason }
    }"
  let assert Ok(_) =
    process.call(worker, 5000, terminal.SubmitCode(_, sequence, code))
  let status = await_idle(worker, 3000)
  let assert Ok(history) = storage.terminal_history(context, id)
  let assert Ok(#(head, terminals.CheckpointCommitted(_, _, next))) =
    list.last(history)
  assert next == terminals.Concluded(Ok("1280 \"Box\""))
  assert status == terminal.Status(False, head)
  let assert Ok(#(_, replayed)) = terminal.replay(history)
  assert replayed == #(head, False)

  // Check raw JSON. The decoder discards any extra fields in these markers.
  // Each of the three Browser and three Screen calls must leave two empty markers.
  let assert Ok(markers) =
    "SELECT count(*) FROM organisation_events
     WHERE organisation = $1 AND entity_type = 'terminal' AND entity_id = $2
       AND (payload->'next' = '{\"key\":\"session\",\"data\":{}}'
         OR payload->'receipt' = '{\"key\":\"session_result\",\"data\":{}}')"
    |> pog.query
    |> pog.parameter(pog.text(context.organisation))
    |> pog.parameter(pog.text(id))
    |> pog.returning(decode.at([0], decode.int))
    |> pog.execute(context.conn)
  assert markers.rows == [12]
}

// Run the same program as the direct CLI in a real box. Only the terminal
// supplies the directory and browser handler. The module bytes come from S3.
pub fn window_and_browser_test() {
  let enabled =
    list.all(
      [
        "EYG_BROWSER_FIXTURE",
        "EYG_WINDOW",
        "EYG_SCREEN_INPUT",
        "EYG_SCREEN_CAPTURE",
      ],
      fn(name) { envoy.get(name) == Ok("1") },
    )
  case enabled {
    False -> Nil
    True -> {
      let context = helpers.context()
      let box = wasm_fixture.with_module(context, "/project", "window.wasm")
      let assert Ok(code) = simplifile.read("../../dark/screen/alongside.eyg")
      let assert Ok(Pointer(id:, sequence: Some(seq))) =
        compute.attach_terminal(context, box)
      let assert Ok(actor.Started(data: worker, ..)) =
        terminal.start_worker(terminal.InitArgs(id), context, helpers.hub())
      let code =
        wasm_fixture.load(
          "window.wasm",
          string.trim(code) <> "(\"/project\", module)",
        )
      let assert Ok(_) =
        process.call(worker, 10_000, terminal.SubmitCode(_, seq, code))
      let _ = await_idle(worker, 6000)
      let assert Ok(history) = storage.terminal_history(context, id)
      let assert Ok(#(_, terminals.CheckpointCommitted(_, _, result))) =
        list.last(history)
      assert result == terminals.Concluded(Ok("Ok({})"))
    }
  }
}
