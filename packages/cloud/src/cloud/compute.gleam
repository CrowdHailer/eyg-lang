//// Compute provides durable execution of EYG programs against versioned filesystems.
//// 
//// A box owns an ordered history of accepted filesystem revisions. Multiple terminals may operate on the same box.
//// Accepted filesystem changes preserve the validity of EYG modules and their imports.
//// Reads are not tracked, so this is not serializable transaction isolation.
//// 
//// Execution proceeds in segments. Each segment starts from a recorded box revision.
//// Its accepted filesystem changes and execution outcome are recorded atomically. Recovery replays recorded segments against their recorded revisions; continued execution after an external response uses the latest revision.
////
//// Schedules and event bindings submit work through the same execution mechanism.
//// Assistance uses that mechanism to run agent tools.
//// 
//// A box can be cloned.
//// 
//// Terminals are code running against the file system.
//// A terminal will suspend when performing external work such as calling a web endpoint.
//// Continuing, once the work is concluded, will pin the new version of the file system.
//// 
//// Resumption is the processes of rebuilding a terminal into memory when a user returns to it.
//// This process is hidden from the user and all terminals appear live, unless explicitly deleted.
//// 
//// ## Shells, terminals and sessions
//// Bash is a shell, and one terminal running Bash is a shell session (an active instance of a shell running inside a terminal window or console).
//// So the shell is the program, a session is an instance and a terminal/console is a user surface
//// 
//// In Windows:
//// - Command Prompt — the traditional Windows command-line shell (cmd.exe).
//// - PowerShell — its newer shell and scripting language.
//// - Windows Terminal — the application that hosts PowerShell, Command Prompt, and other shells.
//// 
//// So the Shell is the program, no word for session/instance is used.
//// Terminal is commonly seen as the UI element.
//// 
//// Apple calls its macOS command-line application Terminal. 
//// The default shell inside it is zsh, but users generally see and open “Terminal.”
////  Apple also has an app called Console, which is for viewing system logs and diagnostic messages—not entering commands.
//// 
//// So Terminal is the consistent user-facing name across both macOS and modern Windows for a command-line interface.
//// 
//// Tmux uses the word session to describe a collection of windows that can be attached too.
//// An individual terminal is a pane (though we see it's easy to equate terminal to pane).
//// 
//// Familiarity with Tmux also supports using the term terminal for individual terminal instance.
//// And potentially the term session can be used in the tmux manner as a persistent setup across multiple terminals, and even boxes.
//// 
//// A terminal is a durable, sequential EYG evaluation context attached to one box.
//// Scope is maintained forever in a terminal, or until clear is called.
//// A terminal acts as a concurrency boundary and will process one code submission at a time.
//// 
//// In the web interface a terminal can be subscribed to and events are streamed to a client.
//// 
//// The term session was avoided because of web sessions and chat sessions, both outside this context but commonly used.
//// 
//// This bounded context does not check users/devices and their permission against workspaces, that is handled by `Access`.
//// The routes into this domain reflect this.
//// POST /boxes creates a new box in the organisation designated by the token.
//// 
//// This bounded context does not implement any chat or agent
//// This is built on top of the compute substrate. (substrate is a good name)
//// The `Assistance` context implements chats/agents.
//// 
//// Secrets are stored per organisation.

import cloud/compute/box
import cloud/compute/terminal
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import gleam/bool
import gleam/dict.{type Dict}
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import ogre/origin
import pog
import simplifile
import unixfs
import unixfs/mfs
import youid/uuid

/// A box and its filesystem revision. Sequence 0 is the empty starting state.
/// 
/// Gets created with sequence 0 if a box is named but not created
pub type Pointer {
  Pointer(id: String, sequence: Int)
}

const publish_attempts = 10

pub fn list_boxes(context: storage.Context) {
  storage.list_boxes(context)
}

/// Create a new named box and return its ID.
pub fn create_named_box(context: storage.Context, name: String) {
  use previous <- result.try(storage.box_registry_version(context))
  storage.create_box(context, name, previous)
}

pub fn create_unnamed_box(
  context: storage.Context,
  hub: origin.Origin,
  root: v1.Cid,
) -> Result(data.Row, box.BoxError) {
  use <- bool.guard(
    root.content_type != unixfs.dag_pb_code,
    Error(box.Invalid(["Expected a directory root"])),
  )
  use Nil <- result.try(box.check(context, hub, root))
  storage.update_filesystem(context, uuid.to_string(uuid.v4()), None, root)
  |> result.map_error(box.database_error)
}

/// Apply a file edit at the client's revision, then merge and check it before publishing.
pub fn edit_file(
  context: storage.Context,
  hub: origin.Origin,
  ref: Pointer,
  action: fn(mfs.Entry) -> mfs.Effect(Result(v1.Cid, simplifile.FileError)),
) -> Result(data.Revision, box.BoxError) {
  use base <- result.try(base_root(context, ref))
  use prepared <- result.try(
    storage.run(context, {
      use root <- mfs.then(root(base))
      action(root)
    })
    |> result.map_error(box.Failed),
  )
  use ours <- result.try(
    result.map_error(prepared, fn(error) {
      box.Invalid([simplifile.describe_error(error)])
    }),
  )
  publish_revision(context, hub, ref.id, base, ours, publish_attempts)
}

/// Returns a cid not an entity as the MFS merge API takes cids
fn base_root(context, ref: Pointer) {
  case ref.sequence {
    0 -> {
      // TODO test no blobs published if box doesn't exist
      use box <- result.try(
        storage.get_box(context, ref.id)
        |> result.map_error(box.database_error),
      )
      case box {
        Some(_) -> Ok(None)
        // TODO separate missing box from missing revision
        None -> Error(box.Missing)
      }
    }
    // This is just a shortcut to not query the DB twice.
    // seq, Some(head) if seq == head.seq -> Ok(Some(head.root))
    seq -> {
      use revision <- result.try(
        storage.get_box_revision(context, ref.id, seq)
        |> result.map_error(box.database_error),
      )
      case revision {
        Some(revision) -> box.stored_root(revision.root) |> result.map(Some)
        None -> Error(box.Missing)
      }
    }
  }
}

fn root(base) {
  case base {
    None -> mfs.Done(mfs.Directory([]))
    Some(root) -> mfs.Get(root, mfs.Done)
  }
}

pub fn write(root, path, bytes) {
  let parents = list.take(path, list.length(path) - 1)
  use root <- mfs.then(mfs.make_directory_all(Some(root), parents))
  use root <- mfs.try(root)
  use edited <- mfs.then(mfs.write(Some(root), path, bytes))

  use edited <- mfs.try(edited)
  use stored <- mfs.Put(edited)
  mfs.Done(Ok(stored.cid))
}

pub fn delete(root, path) {
  use edited <- mfs.then(mfs.delete(Some(root), path))

  use edited <- mfs.try(edited)
  use stored <- mfs.Put(edited)
  mfs.Done(Ok(stored.cid))
}

/// TODO move this into a box module
fn publish_revision(context, hub, id, base, ours, attempts) {
  use head <- result.try(box.latest(context, id))
  let current = option.map(head, fn(head) { head.root })
  use root <- result.try(box.merge(context, base, ours, current))
  let cid = v1.to_string(root)
  case head {
    // TODO test if no changes then there is no event created
    Some(head) if root == head.root -> Ok(data.Revision(head.seq, cid))
    _ -> {
      use Nil <- result.try(box.check(context, hub, root))
      let previous = option.map(head, fn(head) { head.seq })
      case storage.update_filesystem(context, id, previous, root) {
        Ok(row) -> Ok(data.Revision(row.seq, cid))
        // Only one event can extend a predecessor. Retry the original edit against the new head.
        Error(pog.ConstraintViolated(constraint: "entity_version_conflict", ..)) ->
          case attempts {
            1 -> Error(box.Outdated)
            _ -> {
              publish_revision(context, hub, id, base, ours, attempts - 1)
            }
          }
        Error(error) -> Error(box.database_error(error))
      }
    }
  }
}

/// The organisation a box is in, found from the box's id alone, such as for an artifact.
pub fn box_organisation(
  conn: pog.Connection,
  box_id: String,
) -> Result(String, box.BoxError) {
  case data.box_organisation(conn, box_id) {
    Ok(Some(organisation)) -> Ok(organisation)
    Ok(None) -> Error(box.Missing)
    Error(reason) -> Error(box.database_error(reason))
  }
}

/// Every secret of the organisation with its value.
pub fn secrets(
  context: storage.Context,
) -> Result(Dict(String, String), box.BoxError) {
  use secrets <- result.try(
    storage.secrets(context) |> result.map_error(box.database_error),
  )
  list.try_map(secrets, fn(secret) {
    case secret {
      #(name, Ok(value)) -> Ok(#(name, value))
      #(name, Error(Nil)) ->
        Error(box.Failed(
          "the secret " <> name <> " cannot be opened, set it again",
        ))
    }
  })
  |> result.map(dict.from_list)
}

/// The names of the organisation's secrets, their values are never returned.
pub fn secret_names(
  context: storage.Context,
) -> Result(List(String), box.BoxError) {
  secrets(context)
  |> result.map(fn(secrets) { dict.keys(secrets) |> list.sort(string.compare) })
}

/// Add a secret to an organisation, or replace the one with the same name.
/// A name is uppercase letters, digits and underscores, as for environment variables.
pub fn set_secret(
  context: storage.Context,
  name: String,
  value: String,
) -> Result(Nil, box.BoxError) {
  let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
  case
    name != ""
    && list.all(string.to_graphemes(name), string.contains(allowed, _))
  {
    False ->
      Error(
        box.Invalid([
          "A secret name is uppercase letters, digits and underscores",
        ]),
      )
    True ->
      storage.set_secret(context, name, value)
      |> result.map_error(box.database_error)
      |> result.replace(Nil)
  }
}

pub fn delete_secret(
  context: storage.Context,
  name: String,
) -> Result(Nil, box.BoxError) {
  storage.delete_secret(context, name)
  |> result.map_error(box.database_error)
  |> result.replace(Nil)
}

/// Start an unbounded terminal.
/// Every terminal belongs to exactly one box. Starting a terminal without selecting a box creates an unnamed box.
/// POST /terminals
pub fn start_terminal(_organisation: String) {
  panic as "unimplemented"
}

/// Create a new terminal attached to the given box.
/// No terminal_id is accepted because a terminal can only be attached at creation
pub fn attach_terminal(
  context: storage.Context,
  box_id: String,
) -> Result(Pointer, box.BoxError) {
  attach_named_terminal(context, box_id, uuid.to_string(uuid.v4()))
}

/// Attach a terminal with an id chosen by the caller, such as for a tool call.
/// A terminal with the id is already attached if the result is `Outdated`.
pub fn attach_named_terminal(
  context: storage.Context,
  box_id: String,
  terminal_id: String,
) -> Result(Pointer, box.BoxError) {
  use _revision <- result.try(box.latest(context, box_id))
  let event = data.TerminalAttached(terminal_id:, box_id:)
  case storage.append_event(context, event, None) {
    Ok(row) -> Ok(Pointer(terminal_id, sequence: row.seq))
    Error(reason) ->
      case data.is_conflict(reason) {
        True -> Error(box.Outdated)
        False -> Error(box.database_error(reason))
      }
  }
}

/// Start a terminal on a box
/// POST /box_/:box_id/terminals
pub fn submit_code(
  terminals: terminal.Terminals,
  context,
  terminal_id: String,
  cursor: Int,
  code: String,
) -> Result(Int, terminal.Error) {
  terminal.submit_code(terminals, context, terminal_id, cursor, code)
}

/// What the code sent to a terminal returned or why it failed,
/// and the terminal's cursor after it.
pub type Ran {
  Ran(cursor: Int, outcome: Result(String, String))
}

/// Submit code, see `submit_code`, and wait for what it returns.
/// The caller is subscribed to the terminal until its process stops, run code from a process of its own.
pub fn run_code(
  terminals: terminal.Terminals,
  context,
  terminal_id: String,
  cursor: Int,
  code: String,
) -> Result(Ran, terminal.Error) {
  let updates = process.new_subject()
  use Nil <- result.try(terminal.subscribe(
    terminals,
    context,
    terminal_id,
    cursor,
    updates,
  ))
  use submitted <- result.map(terminal.submit_code(
    terminals,
    context,
    terminal_id,
    cursor,
    code,
  ))
  await_outcome(updates, submitted)
}

// Code can make slow requests.
const await_limit = 3_600_000

fn await_outcome(updates, submitted) {
  case process.receive(updates, await_limit) {
    Ok(#(sequence, event)) if sequence > submitted ->
      case outcome(event) {
        Some(outcome) -> Ran(sequence, outcome)
        None -> await_outcome(updates, submitted)
      }
    Ok(_) -> await_outcome(updates, submitted)
    Error(Nil) -> Ran(submitted, Error("the code did not finish in an hour"))
  }
}

/// Stop any work a terminal is currently doing.
/// This commits an event into the terminal history so it is not restarted
pub fn halt_terminal(
  terminals: terminal.Terminals,
  context,
  terminal_id: String,
) -> Result(Nil, terminal.Error) {
  terminal.halt(terminals, context, terminal_id)
}

/// Clear the variables of the code sent to a terminal, code sent after this starts without them.
/// The cursor is as for `submit_code`, the terminal's cursor after clearing is returned.
/// POST /terminals/:terminal_id/clear
pub fn clear_terminal(
  terminals: terminal.Terminals,
  context,
  terminal_id: String,
  cursor: Int,
) -> Result(Int, terminal.Error) {
  terminal.clear(terminals, context, terminal_id, cursor)
}

/// Send the events of a terminal after `after` to the subscriber, then each event as it is recorded.
/// GET /terminals/:terminal_id/events
pub fn subscribe_terminal(
  terminals: terminal.Terminals,
  context,
  terminal_id: String,
  after: Int,
  subscriber,
) -> Result(Nil, terminal.Error) {
  terminal.subscribe(terminals, context, terminal_id, after, subscriber)
}

/// The terminals attached to a box, the most recently attached first.
/// GET /boxes/:box_id/terminals
pub fn box_terminals(
  context: storage.Context,
  box_id: String,
) -> Result(List(String), box.BoxError) {
  storage.box_terminals(context, box_id)
  |> result.map_error(box.database_error)
}

/// The events of a terminal, oldest first, each with when it was recorded in microseconds since the Unix epoch.
pub fn terminal_timeline(
  context: storage.Context,
  terminal_id: String,
) -> Result(List(#(Int, terminals.Event)), box.BoxError) {
  case storage.terminal_timeline(context, terminal_id) {
    Ok([]) -> Error(box.Missing)
    Ok(timeline) -> Ok(timeline)
    Error(reason) -> Error(box.database_error(reason))
  }
}

/// Code sent to a terminal and what it returned or why it failed.
/// Code without an outcome is still running.
pub type Turn {
  Turn(code: String, outcome: Option(Result(String, String)))
}

/// The box of a terminal, the sequence of its last event and the code sent to it.
pub type Transcript {
  Transcript(box_id: String, cursor: Int, turns: List(Turn))
}

/// The box of the terminal, the cursor to send code after and the code sent to it, oldest first.
/// Subscribe to the terminal after the cursor for the events that follow.
/// GET /terminals/:terminal_id
pub fn terminal_transcript(
  context: storage.Context,
  terminal_id: String,
) -> Result(Transcript, box.BoxError) {
  use history <- result.try(
    storage.terminal_history(context, terminal_id)
    |> result.map_error(box.database_error),
  )
  case history, list.last(history) {
    [#(_, terminals.Attached(box_id:)), ..], Ok(#(cursor, _)) ->
      Ok(Transcript(
        box_id:,
        cursor:,
        turns: list.fold(history, [], fn(turns, entry) { turn(turns, entry.1) })
          |> list.reverse,
      ))
    _, _ -> Error(box.Missing)
  }
}

/// The turns of a terminal, the latest first, after the event.
pub fn turn(turns: List(Turn), event: terminals.Event) -> List(Turn) {
  case event, outcome(event), turns {
    terminals.CodeSubmitted(code:, ..), _, _ -> [Turn(code, None), ..turns]
    _, Some(outcome), [turn, ..turns] -> [
      Turn(..turn, outcome: Some(outcome)),
      ..turns
    ]
    _, _, _ -> turns
  }
}

/// What the code returned or why it failed, if the event ends the code running.
pub fn outcome(event: terminals.Event) -> Option(Result(String, String)) {
  case event {
    terminals.CheckpointCommitted(next: terminals.Concluded(outcome), ..) ->
      Some(outcome)
    terminals.CheckpointRejected(reason:, ..) -> Some(Error(reason))
    terminals.Halted -> Some(Error(halted))
    _ -> None
  }
}

const halted = "halted"
