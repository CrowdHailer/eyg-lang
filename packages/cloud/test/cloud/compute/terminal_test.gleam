import cloud/compute/box
import cloud/compute/context.{type Context, Context}
import cloud/compute/event
import cloud/compute/execute
import cloud/compute/terminal
import cloud/file_system
import cloud/helpers
import cloud/serial
import cloud/server
import cloud/storage/data.{type Terminal}
import cloud/terminal_helpers
import eyg/hub/cache
import eyg/ir/tree as ir
import eyg/parser
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/string
import pog

// Start a turn and wait until its request to /slow has arrived.
fn start_request(context, terminal, code) {
  let arrived = process.new_subject()
  let server = server.start(arrived)
  let done = process.new_subject()
  process.spawn_unlinked(fn() {
    process.send(done, terminal_helpers.run(context, terminal, code(server)))
  })
  let assert Ok(release) = process.receive(arrived, 5000)
  #(server, release, done)
}

fn stop_during_request(context, terminal, code) {
  let #(server, _release, done) = start_request(context, terminal, code)
  stop(context, terminal)
  // The code that was running is not answered.
  let assert Ok(Error(box.Stopped)) = process.receive(done, 5000)
  server
}

// Stop the terminal as if the service stopped.
fn stop(context, terminal) {
  let assert Ok(pid) =
    process.subject_owner(terminal_helpers.process(context, terminal))
  process.kill(pid)
}

const write =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

pub fn record_entries_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server = server.start(process.new_subject())
  let code =
    "let n = perform Random(10)\nlet _ = "
    <> write
    <> "\nlet _ = "
    <> server.fetch(server, "GET", "/hello")
    <> "\nn"
  let assert Ok(#(Ok(value), [])) =
    terminal_helpers.run(context, terminal, code)
  let assert [
    event.Input(event.Started(..), first, start),
    event.Output(
      [event.Answered(execute.Number(number))],
      event.Requested(_),
      written,
      event.Merged,
    ),
    event.Input(event.Continued(execute.Fetched(Ok(_))), second, after),
    event.Output([], event.Finished(Ok(finished), []), end, event.Unchanged),
  ] = terminal_helpers.entries(context, terminal)
  assert int.to_string(number) == value
  assert value == finished
  assert start != written
  // The answer continues from the box event of the change.
  assert second > first
  assert written == after
  assert written == end
}

pub fn box_changes_while_waiting_for_a_response_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let #(_server, release, done) =
    start_request(context, terminal, fn(server) {
      "let _ = " <> server.fetch(server, "GET", "/slow") <> "\n" <> read
    })
  let assert Ok(other) =
    box.change(context, terminal.box, fn(root) {
      file_system.write(root, "/a.txt", <<"other">>)
    })
  process.send(release, Nil)
  let assert Ok(Ok(#(Ok(value), _))) = process.receive(done, 5000)
  // The code continues from the latest root after the response.
  assert string.contains(value, "b3RoZXI=")
  let assert [_, _, event.Input(root: after, ..), _] =
    terminal_helpers.entries(context, terminal)
  assert other.root == after
}

pub fn box_changes_while_sleeping_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let done = process.new_subject()
  process.spawn(fn() {
    let code = "let _ = perform Sleep(500)\n" <> read
    process.send(done, terminal_helpers.run(context, terminal, code))
  })
  process.sleep(100)
  // The box is not held while the terminal sleeps.
  let assert Ok(other) =
    box.change(context, terminal.box, fn(root) {
      file_system.write(root, "/a.txt", <<"other">>)
    })
  let assert Ok(Ok(#(Ok(value), _))) = process.receive(done, 5000)
  assert string.contains(value, "b3RoZXI=")
  let assert [
    _,
    event.Output(stop: event.Slept(500), ..),
    event.Input(event.Continued(execute.Slept), _, after),
    _,
  ] = terminal_helpers.entries(context, terminal)
  assert other.root == after
}

pub fn send_get_again_after_stopping_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server =
    stop_during_request(context, terminal, fn(server) {
      server.fetch(server, "GET", "/slow")
    })
  let assert [_, event.Output(stop: event.Requested(..), ..)] =
    terminal_helpers.entries(context, terminal)
  let assert Ok(#(Ok("2"), [])) = terminal_helpers.run(context, terminal, "2")
  assert 2 == server.count_requests(server, http.Get, "/slow")
  let assert [
    _,
    _,
    event.Input(event.Continued(_), ..),
    event.Output(stop: event.Finished(Ok(value), _), ..),
    ..
  ] = terminal_helpers.entries(context, terminal)
  assert string.starts_with(value, "Ok(")
}

pub fn fail_post_after_stopping_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server =
    stop_during_request(context, terminal, fn(server) {
      server.fetch(server, "POST", "/slow")
    })
  let assert Ok(#(Ok("2"), [])) = terminal_helpers.run(context, terminal, "2")
  // The request might have been received so it is not sent again.
  assert 1 == server.count_requests(server, http.Post, "/slow")
  let assert [_, _, _, event.Output(stop: event.Finished(Ok(value), _), ..), ..] =
    terminal_helpers.entries(context, terminal)
  assert string.starts_with(value, "Error(\"network error")
}

pub fn replay_recorded_answers_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let _ =
    stop_during_request(context, terminal, fn(server) {
      "let n = perform Random(1000000)\nlet _ = "
      <> server.fetch(server, "GET", "/slow")
      <> "\nn"
    })
  let assert [
    _,
    event.Output(answers: [event.Answered(execute.Number(number))], ..),
  ] = terminal_helpers.entries(context, terminal)
  let assert Ok(_) = terminal_helpers.run(context, terminal, "1")
  let assert [_, _, _, event.Output(stop: event.Finished(Ok(value), _), ..), ..] =
    terminal_helpers.entries(context, terminal)
  assert int.to_string(number) == value
}

// Change a recorded answer, so the code no longer does what the journal says.
fn tamper(terminal: Terminal, seq, number) {
  let update =
    "UPDATE organisation_events SET payload = jsonb_set(payload, '{answers,0,number}', to_jsonb($4::INT))
    WHERE organisation = $1 AND seq = (
      SELECT seq FROM organisation_events
      WHERE organisation = $1 AND entity_type = 'terminal' AND entity_id = $2 AND kind <> 'start'
      ORDER BY seq OFFSET $3 - 1 LIMIT 1
    )"
    |> pog.query()
    |> pog.parameter(pog.text(terminal.organisation))
    |> pog.parameter(pog.text(terminal.id))
    |> pog.parameter(pog.int(seq))
    |> pog.parameter(pog.int(number))
  let assert Ok(_) = pog.execute(update, helpers.conn())
}

pub fn fail_to_replay_a_journal_that_does_not_match_test() {
  let context = helpers.running(helpers.context())
  let home = helpers.box(context.storage, helpers.unique("tamper"))
  let assert Ok(terminal) = terminal.start(context.storage, home.pointer.id)
  // How long the code sleeps depends on the random number.
  process.spawn_unlinked(fn() {
    terminal_helpers.run(
      context,
      terminal,
      "let n = perform Random(1000)\nlet _ = perform Sleep(!int_add(n, 60000))\nn",
    )
  })
  helpers.wait_until(
    fn() { list.length(terminal_helpers.entries(context, terminal)) == 2 },
    200,
  )
  stop(context, terminal)
  let assert [
    _,
    event.Output(answers: [event.Answered(execute.Number(number))], ..),
  ] = terminal_helpers.entries(context, terminal)
  let _ = tamper(terminal, 2, number + 1)
  let assert Error(box.Failed(reason)) =
    terminal_helpers.run(context, terminal, "1")
  assert reason == "the terminal journal does not match the code"
}

const deny_writes =
  "let pass = (input) -> { Pass(input) }
{
  append_file: pass,
  cwd: pass,
  delete_file: pass,
  env: pass,
  fetch: pass,
  flip: pass,
  make_directory: pass,
  now: pass,
  random: pass,
  read_directory: pass,
  read_file: pass,
  sleep: pass,
  standard_error: pass,
  standard_out: pass,
  write_file: (_) -> { Mock(Error(\"denied\")) }
}"

pub fn replay_with_the_policy_a_turn_started_with_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let _ =
    stop_during_request(context, terminal, fn(server) {
      "let _ = " <> server.fetch(server, "GET", "/slow") <> "\n" <> write
    })
  let context = Context(..context, policy: deny_writes)
  let assert Ok(#(Ok(denied), [])) =
    terminal_helpers.run(context, terminal, write)
  // The unfinished turn ran with the policy it started with.
  let assert [
    _,
    _,
    _,
    event.Output(stop: event.Finished(Ok(allowed), _), ..),
    ..
  ] = terminal_helpers.entries(context, terminal)
  assert "Ok({})" == allowed
  assert "Error(\"denied\")" == denied
}

pub fn secrets_are_fingerprinted_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let assert Ok(Nil) = box.set_secret(context.storage, "KEY", "s3cr3t-value")
  let _ =
    stop_during_request(context, terminal, fn(server) {
      "let key = perform Env(\"KEY\")\nlet _ = "
      <> server.fetch(server, "GET", "/slow")
      <> "\nkey"
    })
  let assert [_, event.Output(answers: [event.Read("KEY", _)], ..)] =
    terminal_helpers.entries(context, terminal)
  assert !string.contains(
    string.inspect(terminal_helpers.entries(context, terminal)),
    "s3cr3t",
  )

  let assert Ok(Nil) = box.set_secret(context.storage, "KEY", "other")
  let assert Error(box.Failed(reason)) =
    terminal_helpers.run(context, terminal, "1")
  assert reason == "the secret KEY has changed since the turn ran"

  let assert Ok(Nil) = box.set_secret(context.storage, "KEY", "s3cr3t-value")
  let assert Ok(_) = terminal_helpers.run(context, terminal, "1")
  let assert [_, _, _, event.Output(stop: event.Finished(Ok(value), _), ..), ..] =
    terminal_helpers.entries(context, terminal)
  assert "Some(\"s3cr3t-value\")" == value
}

// Keep the box process busy until the returned subject is sent to.
fn hold_box(context: Context, id) {
  let assert Ok(home) = box.latest(context.storage, id)
  let process = serial.lookup(context.boxes, id, fn() { home })
  let held = process.new_subject()
  process.spawn(fn() {
    let assert Ok(Nil) =
      serial.call(process, 10_000, fn(open) {
        let release = process.new_subject()
        process.send(held, release)
        let _ = process.receive(release, 10_000)
        #(open, Nil)
      })
  })
  let assert Ok(release) = process.receive(held, 1000)
  release
}

pub fn reading_terminals_do_not_wait_for_the_box_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server = server.start(process.new_subject())
  let release = hold_box(context, terminal.box)
  let code = "let _ = " <> server.fetch(server, "GET", "/hello") <> "\n" <> read
  let assert Ok(#(Ok(value), [])) =
    terminal_helpers.run(context, terminal, code)
  assert string.starts_with(value, "Error(")
  process.send(release, Nil)
}

pub fn reject_a_conflicting_terminal_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server = server.start(process.new_subject())
  let release = hold_box(context, terminal.box)
  // This change waits for the box process first.
  process.spawn(fn() {
    box.change(context, terminal.box, fn(root) {
      file_system.write(root, "/a.txt", <<"other">>)
    })
  })
  process.sleep(100)
  let done = process.new_subject()
  process.spawn(fn() {
    let code =
      "let _ = " <> write <> "\n" <> server.fetch(server, "GET", "/hello")
    process.send(done, terminal_helpers.run(context, terminal, code))
  })
  process.sleep(100)
  process.send(release, Nil)
  let assert Ok(Ok(#(Error(reason), []))) = process.receive(done, 5000)
  assert reason == "File changes conflict\n/a.txt"
  // The request is not made when the changes before it are rejected.
  assert 0 == server.count_requests(server, http.Get, "/hello")
}

pub fn record_a_change_with_its_output_test() {
  let context = helpers.running(helpers.context())
  let home = helpers.box(context.storage, helpers.unique("once"))
  let name = home.pointer.id
  let assert Ok(terminal) = terminal.start(context.storage, name)
  let server = server.start(process.new_subject())
  let release = hold_box(context, name)
  process.spawn_unlinked(fn() {
    let code =
      "let _ = "
      <> write
      <> "\nlet _ = "
      <> server.fetch(server, "GET", "/hello")
      <> "\n2"
    terminal_helpers.run(context, terminal, code)
  })
  // The terminal stops while its change waits to be merged.
  helpers.wait_until(
    fn() { list.length(terminal_helpers.entries(context, terminal)) == 1 },
    200,
  )
  process.sleep(50)
  stop(context, terminal)
  // The box merges the change and records the terminal's output with it.
  process.send(release, Nil)
  helpers.wait_until(
    fn() {
      case terminal_helpers.entries(context, terminal) {
        [_, event.Output(stop: event.Requested(..), change: event.Merged, ..)] ->
          True
        _ -> False
      }
    },
    200,
  )
  let assert Ok(merged) = box.latest(context.storage, name)
  assert merged.sequence > home.pointer.sequence
  // Another change to the same file after the terminal's change was merged.
  let assert Ok(_) =
    box.change(context, name, fn(root) {
      file_system.write(root, "/a.txt", <<"other">>)
    })

  let assert Ok(#(Ok("1"), [])) = terminal_helpers.run(context, terminal, "1")
  // The turn continued from its recorded output, the request was only sent then.
  let assert [
    _,
    _,
    event.Input(event.Continued(_), ..),
    event.Output(stop: event.Finished(Ok(_), _), ..),
    ..
  ] = terminal_helpers.entries(context, terminal)
  assert 1 == server.count_requests(server, http.Get, "/hello")
  let assert Ok(latest) = box.latest(context.storage, name)
  assert Ok(Ok(<<"other">>))
    == box.files(context.storage, file_system.read(latest.root, "/a.txt"))
}

pub fn replay_with_the_packages_a_turn_resolved_test() {
  let context = helpers.running(helpers.context())
  let hub = server.start(process.new_subject())
  let cache = server.release(cache.empty(), "lib", "1")
  let context = Context(..context, origin: server.origin(hub), cache:)
  let terminal = terminal_helpers.terminal(context)
  let _ =
    stop_during_request(context, terminal, fn(server) {
      "let x = @lib\nlet _ = " <> server.fetch(server, "GET", "/slow") <> "\nx"
    })
  let assert [
    _,
    event.Output(
      answers: [event.Pinned("lib", None, _)],
      stop: event.Requested(..),
      ..,
    ),
  ] = terminal_helpers.entries(context, terminal)

  // A new version of the package is released before the terminal resumes.
  let cache = server.release(context.cache, "lib", "2")
  let context = Context(..context, cache:)
  let assert Ok(#(Ok("2"), [])) =
    terminal_helpers.run(context, terminal, "@lib")
  // The turn that stopped finished with the version it started with.
  let assert Ok(value) =
    list.find_map(terminal_helpers.entries(context, terminal), fn(entry) {
      case entry {
        event.Output(stop: event.Finished(Ok(value), _), ..) -> Ok(value)
        _ -> Error(Nil)
      }
    })
  assert "1" == value
}

pub fn fork_a_terminal_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let _ =
    stop_during_request(context, terminal, fn(server) {
      "let _ = " <> write <> "\n" <> server.fetch(server, "GET", "/slow")
    })
  let assert Ok(fork) = terminal.fork(context.storage, terminal)
  // A fork has a copy of the journal.
  assert terminal_helpers.entries(context, terminal)
    == terminal_helpers.entries(context, fork)

  // Both continue the unfinished turn, its change is merged once.
  let assert Ok(_) = terminal_helpers.run(context, terminal, "1")
  let assert Ok(_) = terminal_helpers.run(context, fork, "2")
  let assert Ok(pog.Returned(rows: [moves], ..)) =
    "SELECT count(*) FROM organisation_events
    WHERE organisation = $1 AND entity_type = 'box' AND entity_id = $2"
    |> pog.query()
    |> pog.parameter(pog.text(terminal.organisation))
    |> pog.parameter(pog.text(terminal.box))
    |> pog.returning(decode.field(0, decode.int, decode.success))
    |> pog.execute(helpers.conn())
  assert 1 == moves
  let original = terminal_helpers.entries(context, terminal)
  let forked = terminal_helpers.entries(context, fork)
  assert list.take(original, 2) == list.take(forked, 2)
  assert original != forked
}

pub fn run_a_built_program_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let assert Ok(source) = parser.all_from_string("!int_add(1, 2)")
  let program = ir.map_annotation(source, fn(_) { Nil })
  let assert Ok(#(Ok("3"), [])) =
    terminal_helpers.turn(context, terminal, terminal.Program(program))
  let assert [event.Input(event.Submitted(recorded, _), ..), ..] =
    terminal_helpers.entries(context, terminal)
  assert recorded == program
}

pub fn cancel_a_running_turn_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let #(server, release, done) =
    start_request(context, terminal, fn(server) {
      "let _ = "
      <> write
      <> "\nlet _ = "
      <> server.fetch(server, "GET", "/slow")
      <> "\n1"
    })
  let assert Ok(Nil) = terminal.halt(context, terminal)
  let assert Ok(Error(box.Stopped)) = process.receive(done, 5000)
  process.send(release, Nil)
  let assert [
    event.Input(event.Started(..), ..),
    event.Output(stop: event.Requested(..), ..),
    event.Input(event.Halted, ..),
  ] = terminal_helpers.entries(context, terminal)
  // The cancelled turn is not resumed, its request is not sent again.
  let assert Ok(#(Ok("2"), [])) = terminal_helpers.run(context, terminal, "2")
  assert 1 == server.count_requests(server, http.Get, "/slow")
  // The change made before the request was merged and is kept.
  let assert Ok(#(Ok(value), [])) =
    terminal_helpers.run(context, terminal, read)
  assert string.starts_with(value, "Ok(")
}

pub fn resume_a_stopped_turn_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let server =
    stop_during_request(context, terminal, fn(server) {
      server.fetch(server, "GET", "/slow")
    })
  let assert Ok(Nil) = terminal.resume(context, terminal)
  let assert [
    _,
    _,
    event.Input(event.Continued(_), ..),
    event.Output(stop: event.Finished(Ok(_), _), ..),
  ] = terminal_helpers.entries(context, terminal)
  assert 2 == server.count_requests(server, http.Get, "/slow")
  // Nothing is left to resume.
  let assert Ok(Nil) = terminal.resume(context, terminal)
}

pub fn write_a_skill_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let code =
    "let _ = perform MakeDirectory(\"/skills/greet\")
perform WriteFile({path: \"/skills/greet/SKILL.md\", contents: !string_to_binary(\"---\\nname: greet\\n---\")})"
  let assert Ok(#(Ok("Ok({})"), [])) =
    terminal_helpers.run(context, terminal, code)
  let assert Ok(home) = box.latest(context.storage, terminal.box)
  let assert Ok(Ok(<<"---\nname: greet\n---">>)) =
    box.files(
      context.storage,
      file_system.read(home.root, "/skills/greet/SKILL.md"),
    )
}

pub fn variables_are_kept_until_cleared_test() {
  let context = helpers.running(helpers.context())
  let terminal = terminal_helpers.terminal(context)
  let assert Ok(#(Ok(_), [])) =
    terminal_helpers.run(context, terminal, "let x = 5")
  let assert Ok(#(Ok("6"), [])) =
    terminal_helpers.run(context, terminal, "!int_add(x, 1)")
  // A failed submission leaves the variables as they were.
  let assert Ok(#(Error(_), _)) =
    terminal_helpers.run(context, terminal, "let x = !int_add(x, \"a\")")
  // A process that starts finds the variables from the journal.
  let assert Ok(terminals) = serial.start()
  let restarted = Context(..context, terminals: terminals.data)
  let assert Ok(#(Ok("6"), [])) =
    terminal_helpers.run(restarted, terminal, "!int_add(x, 1)")
  let assert Ok(Nil) = terminal.clear(restarted, terminal)
  let assert Ok(#(Error(_), _)) = terminal_helpers.run(restarted, terminal, "x")
  let assert Ok(terminals) = serial.start()
  let restarted = Context(..context, terminals: terminals.data)
  let assert Ok(#(Error(_), _)) = terminal_helpers.run(restarted, terminal, "x")
  let assert Ok(#(Ok("1"), [])) =
    terminal_helpers.run(restarted, terminal, "let y = 1\ny")
}
