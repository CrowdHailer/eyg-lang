//// Run code in a terminal so that it can be resumed from the terminal's journal.
////
//// Code runs in segments, in the terminal's process, until it finishes, makes a request or sleeps.
//// Before a segment runs its input is appended to the journal, with the box event the segment starts from.
//// When it stops its output is appended, in the same transaction as the box event of the files it changed,
//// so the journal and the box never disagree. A segment that only read files never waits for the box process.
//// A change that conflicts or does not type check is rejected and the request is not made.
//// The code continues from the box's latest root with the rejection as its answer, and fails with it.
//// The response to a request is appended as the input of the next segment as soon as it is received.
////
//// If the process stops, the code is replayed with the recorded answers the next time the terminal is used.
//// A segment whose output was not recorded runs again from its input.
//// A request whose response was not recorded is sent again if it is GET or HEAD,
//// any other request is answered with a network error as it might have been received.
////
//// A terminal made for a tool call or for code sent to a chat runs that code as its only turn, see `once`.
////
//// Each turn records the policy it runs with and the module each package reference resolved to,
//// so a replay runs the same code after the policy changes or a package is released.
//// Code reads the secrets of its box. Secrets are never recorded, a fingerprint of each secret read is recorded instead.
//// If a secret changed the turn cannot be replayed and fails saying which secret changed.

import cloud/compute/box.{stored, transaction}
import cloud/compute/context.{type Context, type Revision, state as execution}
import cloud/compute/event.{type Entry}
import cloud/compute/execute
import cloud/serial
import cloud/storage
import cloud/storage/data.{type Terminal, Terminal}
import eyg/ir/tree as ir
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/erlang/process
import gleam/http
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/pair
import gleam/result
import gleam/string
import multiformats/cid/v1
import pog
import touch_grass/source
import unixfs/mfs

/// What a turn came to and everything it printed.
pub type Outcome =
  #(Result(String, String), List(String))

// What a turn came to with the variables it left, and everything it printed.
type Ended =
  #(Result(#(String, execute.Scope), String), List(String))

type Segment =
  fn(execute.State, v1.Cid) -> execute.Run(#(String, execute.Scope))

type Resume =
  fn(execute.Answer, execute.State, v1.Cid) ->
    execute.Run(#(String, execute.Scope))

// What happens after a segment's output is recorded.
type Next {
  Return(ended: Ended)
  Perform(execute.Wait, Resume)
}

// Where a segment of code stops.
type Stop {
  Stopped(
    state: execute.State,
    outcome: Result(#(String, execute.Scope), String),
    root: v1.Cid,
    output: List(String),
  )
  // A request or sleep is done outside the box process, `stop` is how it is recorded.
  Leaving(
    state: execute.State,
    wait: execute.Wait,
    stop: event.Stop,
    root: v1.Cid,
    resume: Resume,
  )
}

// A terminal's journal as it is written, `last` is the sequence of its latest event, the next entry follows it.
type Writer {
  Writer(terminal: Terminal, last: Int)
}

/// What is sent to a terminal.
pub type Input {
  Code(String)
  /// A program built in a structural editor.
  Program(ir.Node(Nil))
}

/// What a terminal runs code for.
pub type For {
  /// A person, who can send it any number of turns.
  Anyone
  /// The schedule with this name in the box, each run is a turn.
  Scheduled(name: String)
  /// A tool call, its code is the terminal's only turn.
  /// A call made by a chat's llm has the chat, a call sent through the API has none.
  Call(chat: Option(String), call: String)
  /// Code sent to a chat, such as a fenced block in a Discord message, it is the terminal's only turn.
  Sent(chat: String)
}

/// A new terminal in the box, for a person or a schedule.
pub fn start(
  context: storage.Context,
  box: String,
) -> Result(Terminal, box.Reason) {
  create(context, box, Anyone)
}

/// A new terminal in the box, `for` is what it runs code for.
/// A chat's tool call has one terminal, its id is made from the chat and the call,
/// so it conflicts if the call already has one, see `for_call`.
pub fn create(
  context: storage.Context,
  box: String,
  for: For,
) -> Result(Terminal, box.Reason) {
  use _ <- result.try(box.latest(context, box))
  let #(id, schedule, chat, call) = case for {
    Anyone -> #(None, None, None, None)
    Scheduled(name) -> #(None, Some(name), None, None)
    Call(Some(chat), call) -> #(
      Some(call_id(chat, call)),
      None,
      Some(chat),
      Some(call),
    )
    Call(None, call) -> #(None, None, None, Some(call))
    Sent(chat) -> #(None, None, Some(chat), None)
  }
  let id = option.lazy_unwrap(id, box.new_id)
  let started =
    data.TerminalStarted(terminal_id: id, box_id: box, schedule:, chat:, call:)
  storage.append_event(context, started, None)
  |> stored
  |> result.replace(Terminal(organisation: context.organisation, id:, box:))
}

fn call_id(chat, call) {
  "call:" <> chat <> ":" <> call
}

/// The terminal of a chat's tool call.
pub fn for_call(
  context: storage.Context,
  chat: String,
  call: String,
) -> Result(Terminal, box.Reason) {
  find(context, call_id(chat, call))
}

pub fn find(
  context: storage.Context,
  id: String,
) -> Result(Terminal, box.Reason) {
  case stored(storage.get_terminal(context, id)) {
    Ok(Some(terminal)) -> Ok(terminal)
    Ok(None) -> Error(box.Missing)
    Error(reason) -> Error(reason)
  }
}

/// A new terminal in the same box with a copy of the terminal's journal.
pub fn fork(
  context: storage.Context,
  terminal: Terminal,
) -> Result(Terminal, box.Reason) {
  transaction(context, fn(context) {
    use forked <- result.try(create(context, terminal.box, Anyone))
    use entries <- result.try(entries(context, terminal))
    use _ <- result.map(
      list.try_each(entries, fn(entry) {
        data.TerminalRecorded(terminal_id: forked.id, entry:)
        |> storage.append_after_latest(context, _)
        |> stored
      }),
    )
    forked
  })
}

/// A terminal as it is listed.
pub type Listed {
  Listed(
    terminal: Terminal,
    /// The name of its box, an unnamed box has none.
    box: Option(String),
    /// What made it.
    by: Creator,
    /// When it was made, in microseconds since the Unix epoch.
    at: Int,
  )
}

/// What made a terminal.
pub type Creator {
  /// A person, from the web interface or the API.
  Person
  /// The schedule with this name in the terminal's box.
  Schedule(String)
  /// The chat with this id, for one of its llm's tool calls or code sent to it.
  Chat(String)
  /// A tool call sent through the API.
  Tool
}

/// The most recent terminals in the boxes of the organisation, with the name of the box if it has one.
/// Terminals made for a chat are listed with it, terminals in unnamed boxes are left out unless `unnamed` is true.
pub fn recent(
  context: storage.Context,
  limit: Int,
  unnamed: Bool,
) -> Result(List(Listed), box.Reason) {
  storage.recent_terminals(context, limit, unnamed)
  |> stored
  |> result.map(
    list.map(_, fn(listed) {
      let data.ListedTerminal(terminal:, box:, schedule:, chat:, call:, at:) =
        listed
      let by = case schedule, chat, call {
        Some(name), _, _ -> Schedule(name)
        None, Some(chat), _ -> Chat(chat)
        None, None, Some(_) -> Tool
        None, None, None -> Person
      }
      Listed(terminal:, box:, by:, at:)
    }),
  )
}

/// Run a turn in the terminal's process, which runs one turn at a time.
/// The turn has the variables left by the earlier turns, since the terminal was cleared.
pub fn send(
  context: Context,
  terminal: Terminal,
  input: Input,
) -> Result(Outcome, box.Reason) {
  use scope <- in_process(context, terminal)
  run(context, terminal, scope, input) |> finished(scope)
}

/// Forget the variables of the turns so far, later turns start without them.
pub fn clear(context: Context, terminal: Terminal) -> Result(Nil, box.Reason) {
  use scope <- in_process(context, terminal)
  let cleared = {
    use state <- result.try(in_box(context))
    use _ <- result.try(recover(context, state, terminal))
    use box <- result.try(box.latest(context.storage, terminal.box))
    use writer <- result.try(writer(context, terminal))
    append(context, writer, [event.Input(event.Cleared, box.sequence, box.root)])
    |> result.replace(Nil)
  }
  case cleared {
    Ok(Nil) -> #([], Ok(Nil))
    Error(reason) -> #(scope, Error(reason))
  }
}

// The variables after a turn, a turn that fails leaves them as they were.
fn finished(ran: Result(Ended, box.Reason), scope) {
  case ran {
    Ok(#(Ok(#(value, scope)), output)) -> #(scope, Ok(#(Ok(value), output)))
    Ok(#(Error(reason), output)) -> #(scope, Ok(#(Error(reason), output)))
    Error(reason) -> #(scope, Error(reason))
  }
}

/// Run the code as the only turn of a terminal made for it, such as for a tool call.
/// A turn that already started is finished rather than started again, so the code runs once
/// however many times this is called, and each call has what it came to.
pub fn once(
  context: Context,
  terminal: Terminal,
  code: String,
) -> Result(Outcome, box.Reason) {
  use scope <- in_process(context, terminal)
  let ran = {
    use recorded <- result.try(entries(context.storage, terminal))
    case recorded {
      [] ->
        run(context, terminal, scope, Code(code))
        |> finished(scope)
        |> pair.second
      _ -> {
        use state <- result.try(in_box(context))
        use _ <- result.try(recover(context, state, terminal))
        use recorded <- result.try(entries(context.storage, terminal))
        Ok(ended(recorded))
      }
    }
  }
  #(scope, ran)
}

// What the last turn in the entries came to, it has finished or was cancelled.
fn ended(entries: List(Entry)) -> Outcome {
  list.fold(entries, #(Error("the turn did not finish"), []), fn(ended, entry) {
    case entry {
      event.Output(stop: event.Finished(_, output) as stop, change:, ..) -> #(
        outcome(stop, change),
        output,
      )
      event.Input(event.Halted, ..) -> #(Error("halted"), [])
      _ -> ended
    }
  })
}

/// Finish the last turn if it is unfinished, after a turn that is running finishes.
pub fn resume(context: Context, terminal: Terminal) -> Result(Nil, box.Reason) {
  use scope <- in_process(context, terminal)
  let recovered = {
    use state <- result.try(in_box(context))
    recover(context, state, terminal)
  }
  case recovered {
    Ok(Some(ended)) ->
      finished(Ok(ended), scope) |> pair.map_second(result.replace(_, Nil))
    Ok(None) -> #(scope, Ok(Nil))
    Error(reason) -> #(scope, Error(reason))
  }
}

// Run `then` in the terminal's process with the variables of its turns.
// A process that starts finds them by running the turns again with their recorded answers.
fn in_process(
  context: Context,
  terminal: Terminal,
  then: fn(execute.Scope) -> #(execute.Scope, Result(a, box.Reason)),
) -> Result(a, box.Reason) {
  serial.lookup(context.terminals, terminal.id, fn() { None })
  |> serial.call(600_000, fn(loaded) {
    let scope = case loaded {
      Some(scope) -> Ok(scope)
      None -> rebuild(context, terminal)
    }
    case scope {
      Ok(scope) -> {
        let #(scope, result) = then(scope)
        #(Some(scope), result)
      }
      Error(reason) -> #(None, Error(reason))
    }
  })
  |> result.replace_error(box.Stopped)
  |> result.flatten
}

// The variables left by the turns since the terminal was last cleared, found by running them again.
fn rebuild(context: Context, terminal: Terminal) {
  use state <- result.try(in_box(context))
  use entries <- result.map(entries(context.storage, terminal))
  replay_scope(state, entries)
}

// A turn that failed, was halted, has not finished or cannot be run again leaves the variables as they were.
fn replay_scope(base: execute.State, entries) {
  list.fold(turns(since_cleared(entries, entries)), [], fn(scope, turn) {
    let replayed = case turn {
      [event.Input(trigger, ..), ..] -> {
        let state = pins(base, turn)
        use segment <- result.try(begin(state, trigger, scope))
        walk(state, segment, turn)
      }
      _ -> Error(mismatch)
    }
    case replayed {
      Ok(Done(Ok(#(_, scope)))) -> scope
      _ -> scope
    }
  })
}

fn since_cleared(entries, rest) {
  case rest {
    [] -> entries
    [event.Input(event.Cleared, ..), ..rest] -> since_cleared(rest, rest)
    [_, ..rest] -> since_cleared(entries, rest)
  }
}

// The entries of each turn.
fn turns(entries) {
  list.fold(entries, [], fn(turns, entry) {
    case entry, turns {
      event.Input(trigger, ..), _ ->
        case event.starts(trigger) {
          True -> [[entry], ..turns]
          False -> add(turns, entry)
        }
      _, _ -> add(turns, entry)
    }
  })
  |> list.map(list.reverse)
  |> list.reverse
}

fn add(turns, entry) {
  case turns {
    [turn, ..turns] -> [[entry, ..turn], ..turns]
    [] -> []
  }
}

/// Stop a turn that is running and record that it was halted, so it is not resumed.
/// Changes that were merged are kept, a change that was waiting to be merged is not merged.
pub fn halt(context: Context, terminal: Terminal) -> Result(Nil, box.Reason) {
  let process = serial.lookup(context.terminals, terminal.id, fn() { None })
  case process.subject_owner(process) {
    Ok(pid) -> {
      let monitor = process.monitor(pid)
      process.kill(pid)
      let _ =
        process.new_selector()
        |> process.select_specific_monitor(monitor, fn(_) { Nil })
        |> process.selector_receive(5000)
      Nil
    }
    Error(Nil) -> Nil
  }
  use entries <- result.try(entries(context.storage, terminal))
  case unfinished(entries) {
    Error(Nil) -> Ok(Nil)
    Ok(_) -> {
      use box <- result.try(box.latest(context.storage, terminal.box))
      use writer <- result.try(writer(context, terminal))
      append(context, writer, [
        event.Input(event.Halted, box.sequence, box.root),
      ])
      |> result.replace(Nil)
    }
  }
}

// Run a turn in the terminal with the variables in `scope`, an unfinished turn is finished first.
fn run(
  context: Context,
  terminal: Terminal,
  scope: execute.Scope,
  input: Input,
) -> Result(Ended, box.Reason) {
  use state <- result.try(in_box(context))
  use recovered <- result.try(recover(context, state, terminal))
  let scope = case recovered {
    Some(#(Ok(#(_, scope)), _)) -> scope
    _ -> scope
  }
  let #(policy, state) =
    execute.load_policy(
      context.policy,
      source.Inline,
      state,
      execute.template(),
    )
  use policy <- result.try(
    result.map_error(policy, fn(reason) { box.Failed("policy " <> reason) }),
  )
  let stored = mfs.File(<<context.policy:utf8>>)
  use Nil <- result.try(
    execute.files(mfs.Put(stored, mfs.Done), state)
    |> result.replace(Nil)
    |> result.map_error(box.Failed),
  )
  let stored = mfs.identify(stored).cid
  use #(trigger, segment) <- result.try(case input {
    Code(code) ->
      Ok(#(event.Started(code, stored), program(policy, scope, code)))
    Program(source) ->
      Ok(#(event.Submitted(source, stored), built(policy, scope, source)))
  })
  use box <- result.try(box.latest(context.storage, terminal.box))
  let input = event.Input(trigger, box.sequence, box.root)
  use writer <- result.try(writer(context, terminal))
  use writer <- result.try(append(context, writer, [input]))
  // Packages pinned while loading the policy are recorded with the first segment.
  drive(context, writer, state, segment, box.root, dict.new())
}

fn program(policy, scope, code) -> Segment {
  fn(state, root) {
    execute.run_in(scope, code, state, policy, root, fn(_) { Nil })
  }
}

fn built(policy, scope, source) -> Segment {
  fn(state, root) {
    execute.program(scope, source, state, policy, root, fn(_) { Nil })
  }
}

/// What a turn that finished came to, a change that was rejected fails the turn.
pub fn outcome(
  stop: event.Stop,
  change: event.Change,
) -> Result(String, String) {
  case stop, change {
    event.Finished(_, _), event.Rejected(reason) -> Error(reason)
    event.Finished(outcome, _), _ -> outcome
    _, _ -> Error("the turn did not finish")
  }
}

// The code of a turn from the trigger that started it.
fn begin(state, trigger, scope) -> Result(Segment, String) {
  case trigger {
    event.Started(code, policy) -> {
      use policy <- result.map(load_policy(state, policy))
      program(policy, scope, code)
    }
    event.Submitted(source, policy) -> {
      use policy <- result.map(load_policy(state, policy))
      built(policy, scope, source)
    }
    _ -> Error(mismatch)
  }
}

// The policy a turn was started with.
fn load_policy(state: execute.State, cid) {
  use bytes <- result.try(
    execute.files(mfs.read(cid, []), state)
    |> result.replace_error(Nil)
    |> result.try(result.replace_error(_, Nil))
    |> result.replace_error("the policy " <> v1.to_string(cid) <> " is missing"),
  )
  use code <- result.try(
    bit_array.to_string(bytes)
    |> result.replace_error(
      "the policy " <> v1.to_string(cid) <> " is not text",
    ),
  )
  execute.load_policy(code, source.Inline, state, execute.template()).0
}

// The packages pinned in `state` that were not pinned `before`.
fn pinned(before, state: execute.State) {
  dict.drop(state.pins, dict.keys(before))
  |> dict.to_list
  |> list.filter_map(fn(pin) {
    case pin {
      #(ir.Package(package), module) -> Ok(event.Pinned(package, None, module))
      #(ir.Version(package, version), module) ->
        Ok(event.Pinned(package, Some(version), module))
      _ -> Error(Nil)
    }
  })
}

// Run a segment from `start`, whose input is recorded, then record its output and continue.
fn drive(context: Context, writer, state, segment: Segment, start, before) {
  let #(stop, answers) = perform(segment(state, start), [])
  let answers = list.append(pinned(before, stop.state), answers)
  let #(recorded, root, next) = ending(stop, start)
  let output = event.Output(answers, recorded, root, _)
  settle(context, writer, stop.state, start, root, output, next)
}

// How a stop is recorded, the root of the change the segment made and what happens next.
fn ending(stop, start) {
  case stop {
    Stopped(_, outcome, root, output) -> {
      // Code that fails changes nothing.
      let root = case outcome {
        Ok(_) -> root
        Error(_) -> start
      }
      let recorded = result.map(outcome, pair.first)
      #(event.Finished(recorded, output), root, Return(#(outcome, output)))
    }
    Leaving(_, wait, stop, root, resume) -> #(stop, root, Perform(wait, resume))
  }
}

// Record the output of a segment with its change, then continue.
// A change is merged into the box in the same transaction as the output is recorded.
fn settle(
  context: Context,
  writer: Writer,
  state: execute.State,
  start,
  root,
  output,
  next,
) {
  case root == start {
    True -> {
      use writer <- result.try(
        append(context, writer, [output(event.Unchanged)]),
      )
      proceed(context, writer, state, next)
    }
    False -> {
      let merged =
        box.merge_with(
          context,
          writer.terminal.box,
          start,
          root,
          fn(merged, storage) {
            case merged {
              box.Accepted(_) -> rows(writer, [output(event.Merged)])(storage)
              box.Refused(reason, current) ->
                case rejected(reason) {
                  Ok(reason) ->
                    rows(writer, refused(output, reason, next, current))(
                      storage,
                    )
                  Error(_) -> Ok(Nil)
                }
            }
          },
        )
      case merged {
        Ok(box.Accepted(_)) -> {
          use writer <- result.try(refresh(context, writer))
          proceed(context, writer, state, next)
        }
        Ok(box.Refused(reason, current)) -> {
          use reason <- result.try(rejected(reason))
          use writer <- result.try(refresh(context, writer))
          case next {
            Return(#(_, output)) -> Ok(#(Error(reason), output))
            // The code continues from the box that refused the change, without it.
            Perform(_, resume) ->
              drive(
                context,
                writer,
                state,
                continue(resume, execute.Rejected(reason)),
                current.root,
                state.pins,
              )
          }
        }
        Error(reason) -> Error(reason)
      }
    }
  }
}

// The entries recorded when the box refuses a change, code that is waiting continues with the rejection.
fn refused(output, reason, next, current: Revision) {
  case next {
    Return(..) -> [output(event.Rejected(reason))]
    Perform(..) -> [
      output(event.Rejected(reason)),
      event.Input(
        event.Continued(execute.Rejected(reason)),
        current.sequence,
        current.root,
      ),
    ]
  }
}

// After a segment's output is recorded, finish or wait for the answer the code stopped for.
fn proceed(context: Context, writer, state, next) {
  case next {
    Return(ended) -> Ok(ended)
    Perform(wait, resume) -> answer(context, writer, state, wait, resume)
  }
}

// A response is recorded as soon as it is received, as the input of the next segment.
fn answer(context: Context, writer: Writer, state, wait, resume) {
  let answer = execute.perform(wait, state)
  continue_with(context, writer, state, resume, answer)
}

// Record the answer as the input of the next segment, then run it from the box's latest root.
fn continue_with(
  context: Context,
  writer: Writer,
  state: execute.State,
  resume,
  answer,
) {
  use current <- result.try(box.latest(context.storage, writer.terminal.box))
  let input =
    event.Input(event.Continued(answer), current.sequence, current.root)
  use writer <- result.try(append(context, writer, [input]))
  drive(
    context,
    writer,
    state,
    continue(resume, answer),
    current.root,
    state.pins,
  )
}

// Answer every effect that does not leave the box process.
fn perform(run, answers) {
  case stop(run) {
    Ok(stop) -> #(stop, list.reverse(answers))
    Error(#(wait, state, root, resume)) -> {
      let answer = execute.perform(wait, state)
      let recorded = case wait, answer {
        execute.Env(name), execute.Secret(value) ->
          event.Read(name, fingerprint(name, value))
        _, _ -> event.Answered(answer)
      }
      perform(resume(answer, state, root), [recorded, ..answers])
    }
  }
}

// Enough to notice a secret has changed, a weak secret could be guessed from it.
fn fingerprint(name, value) {
  let value = case value {
    Some(value) -> <<1, value:utf8>>
    None -> <<0>>
  }
  let assert Ok(hash) =
    crypto.hash(crypto.Sha256, <<name:utf8, 0, value:bits>>)
    |> bit_array.slice(0, 8)
  string.lowercase(bit_array.base16_encode(hash))
}

// Code stops when it finishes, makes a request or sleeps.
fn stop(run) {
  case run {
    execute.Finished(outcome, state, root, output) ->
      Ok(Stopped(state, outcome, root, list.reverse(output)))
    execute.Waiting(execute.Fetch(request) as wait, state, root, resume) ->
      Ok(Leaving(state, wait, event.Requested(request), root, resume))
    execute.Waiting(execute.Sleep(milliseconds) as wait, state, root, resume) ->
      Ok(Leaving(state, wait, event.Slept(milliseconds), root, resume))
    execute.Waiting(wait, state, root, resume) ->
      Error(#(wait, state, root, resume))
  }
}

// A change the box does not accept fails the turn.
fn rejected(reason) {
  case reason {
    box.Invalid(errors) ->
      Ok("File changes rejected\n" <> string.join(errors, "\n"))
    box.Conflict(paths) ->
      Ok("File changes conflict\n" <> string.join(paths, "\n"))
    _ -> Error(reason)
  }
}

fn writer(context: Context, terminal: Terminal) -> Result(Writer, box.Reason) {
  case stored(storage.terminal_version(context.storage, terminal.id)) {
    Ok(Some(last)) -> Ok(Writer(terminal, last))
    Ok(None) -> Error(box.Missing)
    Error(reason) -> Error(reason)
  }
}

// The writer after entries it appended.
fn refresh(context: Context, written: Writer) {
  writer(context, written.terminal)
}

// Record the entries in the storage. The first follows the event the writer last read, so it fails if another
// process appended since, the others follow the entry before them.
fn rows(
  writer: Writer,
  entries: List(Entry),
) -> fn(storage.Context) -> Result(Nil, pog.QueryError) {
  let terminal = writer.terminal
  fn(storage) {
    list.index_fold(entries, Ok(Nil), fn(recorded, entry, i) {
      use Nil <- result.try(recorded)
      let event = data.TerminalRecorded(terminal_id: terminal.id, entry:)
      case i {
        0 -> storage.append_event(storage, event, Some(writer.last))
        _ -> storage.append_after_latest(storage, event)
      }
      |> result.replace(Nil)
    })
  }
}

// Append entries to the journal. It fails if another process appended first.
fn append(context: Context, writer: Writer, entries: List(Entry)) {
  use Nil <- result.try(
    transaction(context.storage, fn(storage) {
      stored(rows(writer, entries)(storage))
    }),
  )
  refresh(context, writer)
}

/// Every entry in the terminal's journal, with the time it was recorded in microseconds.
pub fn history(
  context: storage.Context,
  terminal: Terminal,
) -> Result(List(#(Int, Entry)), box.Reason) {
  use recorded <- result.try(
    stored(storage.terminal_entries(context, terminal.id)),
  )
  list.try_map(recorded, fn(recorded) {
    let start = case recorded.start, recorded.root {
      Some(start), Some(root) ->
        case v1.from_string(root) {
          Ok(#(root, _)) -> Some(#(start, root))
          Error(_) -> None
        }
      // A box with no file system events has empty files.
      Some(start), None -> Some(#(start, box.empty()))
      None, _ -> None
    }
    json.parse(recorded.entry, event.decoder(start))
    |> result.map(fn(entry) { #(recorded.at, entry) })
    |> result.map_error(fn(reason) { box.Failed(string.inspect(reason)) })
  })
}

fn entries(context, terminal) {
  history(context, terminal)
  |> result.map(list.map(_, fn(entry) { entry.1 }))
}

// How far the entries of a turn go.
type Position {
  // The turn finished, or was halted.
  Done(Result(#(String, execute.Scope), String))
  // The segment's input is recorded, its output was not.
  Stalled(Segment, execute.State, v1.Cid)
  // The segment stopped to wait, the answer was not recorded.
  Unanswered(execute.Wait, Resume, execute.State)
}

// Finish the last turn if the process running it stopped, it runs with the variables of the turns before it.
fn recover(
  context: Context,
  base: execute.State,
  terminal: Terminal,
) -> Result(Option(Ended), box.Reason) {
  use entries <- result.try(entries(context.storage, terminal))
  case unfinished(entries) {
    Error(Nil) -> Ok(None)
    Ok(#(before, turn)) -> {
      use writer <- result.try(writer(context, terminal))
      let state = pins(base, turn)
      let scope = replay_scope(base, before)
      let position = case turn {
        [event.Input(trigger, ..), ..] -> {
          use segment <- result.try(begin(state, trigger, scope))
          walk(state, segment, turn)
        }
        _ -> Error(mismatch)
      }
      case position {
        Ok(Stalled(segment, state, start)) ->
          drive(context, writer, state, segment, start, state.pins)
        // A request that might have been received is not sent again.
        Ok(Unanswered(execute.Fetch(request), resume, state))
          if request.method != http.Get && request.method != http.Head
        -> {
          let answer =
            execute.Fetched(Error(
              "network error, the terminal stopped before the response was recorded",
            ))
          continue_with(context, writer, state, resume, answer)
        }
        // A sleep that was stopped is started again.
        Ok(Unanswered(wait, resume, state)) ->
          answer(context, writer, state, wait, resume)
        Ok(Done(_)) -> Error(box.Failed(mismatch))
        Error(reason) -> Error(box.Failed(reason))
      }
      |> result.map(Some)
    }
  }
}

// The entries before the last turn and the entries of the turn, if it has not finished.
fn unfinished(entries: List(Entry)) {
  let last =
    list.index_fold(entries, Error(Nil), fn(last, entry, i) {
      case entry {
        event.Input(trigger, ..) ->
          case event.starts(trigger) {
            True -> Ok(i)
            False -> last
          }
        _ -> last
      }
    })
  use i <- result.try(last)
  let #(before, turn) = list.split(entries, i)
  let ended =
    list.any(turn, fn(entry) {
      case entry {
        event.Output(stop: event.Finished(..), ..) -> True
        event.Input(event.Halted, ..) -> True
        _ -> False
      }
    })
  case ended {
    True -> Error(Nil)
    False -> Ok(#(before, turn))
  }
}

// A package resolves to the same module throughout a turn, so the pins from all of a turn's outputs
// are set before it is replayed.
fn pins(state: execute.State, turn: List(Entry)) {
  let pins =
    list.fold(turn, dict.new(), fn(pins, entry) {
      case entry {
        event.Output(answers:, ..) ->
          list.fold(answers, pins, fn(pins, answer) {
            case answer {
              event.Pinned(package, None, module) ->
                dict.insert(pins, ir.Package(package), module)
              event.Pinned(package, Some(version), module) ->
                dict.insert(pins, ir.Version(package, version), module)
              _ -> pins
            }
          })
        _ -> pins
      }
    })
  execute.State(..state, pins:)
}

// Code in a box reads the secrets of the box's organisation.
fn in_box(context: Context) -> Result(execute.State, box.Reason) {
  use secrets <- result.map(box.secrets(context.storage))
  execution(context, secrets)
}

/// Run the code again with the answers that were recorded, from the input that starts the turn.
fn walk(state, segment: Segment, entries) {
  case entries {
    [event.Input(root: start, ..), ..entries] ->
      case entries {
        [] -> Ok(Stalled(segment, state, start))
        [event.Output(answers, recorded, root, change), ..entries] -> {
          let answers =
            list.filter(answers, fn(answer) {
              case answer {
                event.Pinned(..) -> False
                _ -> True
              }
            })
          use stop <- result.try(replay_answers(segment(state, start), answers))
          let #(stopped, changed, next) = ending(stop, start)
          let state = stop.state
          case stopped == recorded && changed == root, next, change, entries {
            False, _, _, _ -> Error(mismatch)
            True, Return(ended), _, _ -> Ok(Done(ended.0))
            True, Perform(wait, resume), _, [] ->
              case change {
                // The rejection is recorded with the output, as the next input.
                event.Rejected(_) -> Error(mismatch)
                _ -> Ok(Unanswered(wait, resume, state))
              }
            True, Perform(_, _), _, [event.Input(event.Halted, ..), ..] ->
              Ok(Done(Error("halted")))
            True,
              Perform(_, resume),
              _,
              [event.Input(event.Continued(answer), ..), ..] as entries
            -> walk(state, continue(resume, answer), entries)
            True, _, _, _ -> Error(mismatch)
          }
        }
        _ -> Error(mismatch)
      }
    _ -> Error(mismatch)
  }
}

fn continue(resume: Resume, answer) -> Segment {
  fn(state, root) { resume(answer, state, root) }
}

fn replay_answers(run, answers) {
  case stop(run), answers {
    Ok(stop), [] -> Ok(stop)
    // The secret is read again, it must be the one that was read before.
    Error(#(execute.Env(name), state, root, resume)),
      [event.Read(recorded, fingerprint_), ..answers]
      if name == recorded
    -> {
      let value = dict.get(state.secrets, name) |> option.from_result
      case fingerprint(name, value) == fingerprint_ {
        True ->
          resume(execute.Secret(value), state, root)
          |> replay_answers(answers)
        False ->
          Error("the secret " <> name <> " has changed since the turn ran")
      }
    }
    Error(#(_, state, root, resume)), [event.Answered(answer), ..answers] ->
      replay_answers(resume(answer, state, root), answers)
    _, _ -> Error(mismatch)
  }
}

const mismatch = "the terminal journal does not match the code"
