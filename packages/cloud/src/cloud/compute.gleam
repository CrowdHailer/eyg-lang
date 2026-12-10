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

import cloud/compute/terminal
import cloud/compute/validity
import cloud/file_system
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import gleam/bool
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

pub type BoxError {
  Missing
  Conflict
  Outdated
  Invalid(List(String))
  Failed(String)
}

type Snapshot {
  Snapshot(seq: Int, root: v1.Cid)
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
) -> Result(data.Row, BoxError) {
  use <- bool.guard(
    root.content_type != unixfs.dag_pb_code,
    Error(Invalid(["Expected a directory root"])),
  )
  use Nil <- result.try(check(context, hub, root))
  storage.update_filesystem(context, uuid.to_string(uuid.v4()), None, root)
  |> result.map_error(database_error)
}

/// Apply a file edit at the client's revision, then merge and check it before publishing.
pub fn edit_file(
  context: storage.Context,
  hub: origin.Origin,
  ref: Pointer,
  action: fn(mfs.Entry) -> mfs.Effect(Result(v1.Cid, simplifile.FileError)),
) -> Result(data.Revision, BoxError) {
  use base <- result.try(base_root(context, ref))
  use prepared <- result.try(
    storage.run(context, {
      use root <- mfs.then(root(base))
      action(root)
    })
    |> result.map_error(Failed),
  )
  use ours <- result.try(
    result.map_error(prepared, fn(error) {
      Invalid([simplifile.describe_error(error)])
    }),
  )
  publish_revision(context, hub, ref.id, base, ours, publish_attempts)
}

fn latest(context, id) -> Result(Option(Snapshot), BoxError) {
  use found <- result.try(
    storage.get_box(context, id) |> result.map_error(database_error),
  )
  case found {
    Some(data.Box(seq: None, root: None, ..)) -> Ok(None)
    Some(data.Box(seq: Some(seq), root: Some(root), ..)) -> {
      use root <- result.map(stored_root(root))
      Some(Snapshot(seq, root))
    }
    Some(_) -> Error(Failed("Invalid stored filesystem revision"))
    None -> Error(Missing)
  }
}

/// Returns a cid not an entity as the MFS merge API takes cids
fn base_root(context, ref: Pointer) {
  case ref.sequence {
    0 -> {
      // TODO test no blobs published if box doesn't exist
      use box <- result.try(
        storage.get_box(context, ref.id)
        |> result.map_error(database_error),
      )
      case box {
        Some(_) -> Ok(None)
        // TODO separate missing box from missing revision
        None -> Error(Missing)
      }
    }
    // This is just a shortcut to not query the DB twice.
    // seq, Some(head) if seq == head.seq -> Ok(Some(head.root))
    seq -> {
      use revision <- result.try(
        storage.get_box_revision(context, ref.id, seq)
        |> result.map_error(database_error),
      )
      case revision {
        Some(revision) -> stored_root(revision.root) |> result.map(Some)
        None -> Error(Missing)
      }
    }
  }
}

fn stored_root(root) {
  file_system.parse_root(root)
  |> result.replace_error(Failed("Invalid stored filesystem root"))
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
  use head <- result.try(latest(context, id))
  let current = option.map(head, fn(head) { head.root })
  use root <- result.try(merge(context, base, ours, current))
  let cid = v1.to_string(root)
  case head {
    // TODO test if no changes then there is no event created
    Some(head) if root == head.root -> Ok(data.Revision(head.seq, cid))
    _ -> {
      use Nil <- result.try(check(context, hub, root))
      let previous = option.map(head, fn(head) { head.seq })
      case storage.update_filesystem(context, id, previous, root) {
        Ok(row) -> Ok(data.Revision(row.seq, cid))
        // Only one event can extend a predecessor. Retry the original edit against the new head.
        Error(pog.ConstraintViolated(constraint: "entity_version_conflict", ..)) ->
          case attempts {
            1 -> Error(Outdated)
            _ -> {
              publish_revision(context, hub, id, base, ours, attempts - 1)
            }
          }
        Error(error) -> Error(database_error(error))
      }
    }
  }
}

fn merge(context, base, ours, current) {
  // Root sizes are not used in directory links; only their CIDs matter here.
  let stored = mfs.Stored(_, 0)
  let effect =
    mfs.merge(
      option.map(base, stored),
      Some(stored(ours)),
      option.map(current, stored),
    )
  use merged <- result.try(
    storage.run(context, effect) |> result.map_error(Failed),
  )
  case merged {
    Ok(Some(root)) -> Ok(root.cid)
    _ -> Error(Conflict)
  }
}

fn check(context, hub, root) {
  use errors <- result.try(
    validity.check(context, root, hub) |> result.map_error(Failed),
  )
  case errors {
    [] -> Ok(Nil)
    _ -> Error(Invalid(errors))
  }
}

fn database_error(error: pog.QueryError) -> BoxError {
  Failed(string.inspect(error))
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
) -> Result(Pointer, BoxError) {
  use _revision <- result.try(latest(context, box_id))
  let terminal_id = uuid.to_string(uuid.v4())
  let event = data.TerminalAttached(terminal_id:, box_id:)
  case storage.append_event(context, event, None) {
    Ok(row) -> Ok(Pointer(terminal_id, sequence: row.seq))
    Error(reason) -> Error(database_error(reason))
  }
}

/// Start a terminal on a box
/// POST /box_/:box_id/terminals
pub fn submit_code(context, terminal_id: String, cursor: Int, code: String) {
  let assert Ok(history) = storage.terminal_history(context, terminal_id)

  // First event is always attached
  use source <- result.try(
    terminal.check(code) |> result.map_error(fn(reason) { Invalid([reason]) }),
  )
  let #(box_id, #(previous, working)) = replay(history)
  case cursor == previous {
    True -> Nil
    False -> panic as "concurrency check"
  }
  case working {
    False -> Nil
    True -> panic as "still working"
  }
  use snapshot <- result.try(latest(context, box_id))
  let base = option.unwrap(snapshot, Snapshot(seq: 0, root: empty_dir()))
  let event = data.CodeSubmitted(terminal_id:, base: base.seq, code:)

  // storage accepts an org bound context, maybe it should be moved to org/tenant as a name not storage
  case storage.append_event(context, event, Some(previous)) {
    Ok(row) -> {
      let outcome = terminal.run(source)
      // Outcome is saved as a string because we don't need that value going forward
      // TODO source should be commited as AST because that is stable
      // echo outcome
      // TODO run the code
      // save with the latest box
      // update filesystem/then is the process of using a transaction
      // TODO equivalent of publish
      let next = case outcome {
        Ok(value) -> terminals.Concluded(Ok(value))
        Error(reason) -> terminals.Concluded(Error(reason))
      }
      let merged = base.seq
      let unchanged = base.root

      // TODO don't save box event if no fs root
      let event =
        data.CheckpointCommitted(terminal_id:, root: unchanged, merged:, next:)
      case storage.append_event(context, event, Some(row.seq)) {
        Ok(_) -> Ok(Nil)
        Error(reason) -> Error(database_error(reason))
      }
    }
    Error(reason) -> Error(database_error(reason))
  }
}

fn replay(history) {
  case history {
    [#(seq, terminals.Attached(box_id:)), ..rest] -> #(
      box_id,
      do_replay(rest, seq, False),
    )
    _ -> panic as "first event should always be attached"
  }
}

fn do_replay(rest, seq, working) {
  case rest {
    [#(seq, event), ..rest] -> {
      let working = case event {
        terminals.Attached(..) -> False
        terminals.CodeSubmitted(..) -> True
        terminals.CheckpointCommitted(next:, ..) ->
          case next {
            terminals.Fetch(_) -> True
            terminals.Concluded(_) -> False
          }
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

/// Stop any work a terminal is currently doing.
/// This commits an event into the terminal history so it is not restarted
pub fn halt_terminal(_terminal_id: String) {
  panic as "unimplemented"
}

pub fn empty_dir() {
  let stored = mfs.identify(mfs.Directory([]))
  stored.cid
}
