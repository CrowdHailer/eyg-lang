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
//// This bounded context does not check users/devices and their permission against organisations, that is handled by `Access`.
//// The routes into this domain reflect this.
//// POST /boxes creates a new box in the organisation designated by the token.
//// 
//// This bounded context does not implement any chat or agent
//// This is built on top of the compute substrate. (substrate is a good name)
//// The `Assistance` context implements chats/agents.
//// 
//// Secrets are stored per organisation.

import cloud/compute/box
import cloud/compute/context as compute_context
import cloud/compute/event
import cloud/compute/terminal
import cloud/file_system
import cloud/storage
import cloud/storage/data
import gleam/bool
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import pog
import simplifile
import touch_grass/file_system/read_directory
import unixfs
import unixfs/mfs
import youid/uuid

/// Compute works in one organisation, every box and terminal it reaches is the organisation's.
pub type Context =
  compute_context.Context

/// A box, by the name it is shared with in its organisation, and its latest revision.
pub type Box {
  Box(name: Option(String), pointer: Pointer, root: v1.Cid)
}

/// Combination of an ID and a sequence for an event stream
/// The sequence of a box is its file system event, a box with none is at sequence 0 and its files are empty.
pub type Pointer {
  Pointer(id: String, sequence: Int)
}

pub type Reason =
  box.Reason

pub type Terminal =
  data.Terminal

/// What is sent to a terminal, code or a program built in a structural editor.
pub type Input =
  terminal.Input

/// What a submission came to and everything it printed.
pub type Outcome =
  terminal.Outcome

pub type Entry =
  event.Entry

pub fn list_boxes(context: storage.Context) {
  storage.list_boxes(context)
}

/// The sequence of the last update to the organisation's name registry, the `previous` of the next name.
pub fn names_version(context: storage.Context) -> Result(Option(Int), Reason) {
  box.names_version(context)
}

/// Create a new named box
/// 
/// The previous value is the previous sequence of the last update to the organisations name registry
/// The box will b e created with an empty filesystem
/// A name is lowercase letters, digits and dashes, it is `Taken` if a box had it and `Outdated` if the registry changed since `previous`.
pub fn create_named_box(
  context: storage.Context,
  name: String,
  previous: Option(Int),
) {
  box.create(context, name, previous)
}

pub fn files(
  context: storage.Context,
  effect: mfs.Effect(a),
) -> Result(a, String) {
  storage.run(context, effect)
}

pub type CreateBoxError {
  FilesystemError(String)
  DatabaseError(pog.QueryError)
}

pub fn create_unnamed_box(context: storage.Context, root: v1.Cid) {
  use <- bool.guard(
    root.content_type != unixfs.dag_pb_code,
    Error(FilesystemError("Expected a directory root")),
  )
  // A persisted root alone is insufficient: its links must resolve in this organisation too.
  use _ <- result.try(
    files(context, mfs.files(root)) |> result.map_error(FilesystemError),
  )
  storage.update_filesystem(context, uuid.to_string(uuid.v4()), None, root)
  |> result.map_error(DatabaseError)
}

/// A new box starting with the files of the revision `source`, named as `create_named_box` names a box.
pub fn clone_box(
  context: storage.Context,
  source: Pointer,
  name: String,
  previous: Option(Int),
) -> Result(data.Row, Reason) {
  use from <- result.try(at(context, source))
  box.clone(context, from, name, previous)
}

/// The box that a `create_named_box` or `clone_box` named.
pub fn named_box(
  context: storage.Context,
  row: data.Row,
) -> Result(Box, Reason) {
  use id <- result.try(box.renamed(row))
  get_box(context, id)
}

pub fn get_box(context: storage.Context, id: String) -> Result(Box, Reason) {
  box.latest(context, id) |> result.map(public)
}

/// What is at a path of a box.
pub type Node {
  Directory(List(#(String, read_directory.Entry)))
  File(BitArray)
}

/// The directory or file at the path, in the revision of the box, and the box at that revision.
pub fn read(
  context: storage.Context,
  ref: Pointer,
  path: String,
) -> Result(#(Box, Node), Reason) {
  use found <- result.try(at(context, ref))
  case files(context, file_system.read_directory(found.root, path)) {
    Ok(Ok(entries)) -> Ok(#(public(found), Directory(entries)))
    _ ->
      case files(context, file_system.read(found.root, path)) {
        Ok(Ok(bytes)) -> Ok(#(public(found), File(bytes)))
        _ -> Error(box.Missing)
      }
  }
}

/// A file in the files at the root, a root never changes so it needs no box.
pub fn file_at(
  context: storage.Context,
  root: v1.Cid,
  path: String,
) -> Result(BitArray, Nil) {
  let path = string.split(path, "/") |> list.filter(fn(part) { part != "" })
  files(context, mfs.read(root, path))
  |> result.replace_error(Nil)
  |> result.try(result.replace_error(_, Nil))
}

/// Write a file, missing directories are created.
/// The change is made to the revision of `ref` and merged into the box, it conflicts if the file changed since.
pub fn write_file(
  context: Context,
  ref: Pointer,
  path: String,
  bytes: BitArray,
) -> Result(Box, Reason) {
  use root <- change(context, ref)
  use root <- mfs.then(file_system.make_directory(root, path <> "/.."))
  use root <- mfs.try(root)
  file_system.write(root, path, bytes)
}

/// Delete a file or directory, as `write_file` makes changes.
pub fn delete_file(
  context: Context,
  ref: Pointer,
  path: String,
) -> Result(Box, Reason) {
  use root <- change(context, ref)
  file_system.delete(root, path)
}

fn change(context: Context, ref: Pointer, effect) {
  use from <- result.try(at(context.storage, ref))
  case box.files(context.storage, effect(from.root)) {
    Ok(Ok(root)) -> box.merge(context, ref.id, from.root, root)
    Ok(Error(reason)) -> Error(box.Invalid([simplifile.describe_error(reason)]))
    Error(reason) -> Error(reason)
  }
  |> result.map(public)
}

/// The names of the organisation's secrets, their values are never returned.
pub fn secret_names(context: storage.Context) -> Result(List(String), Reason) {
  box.secrets(context)
  |> result.map(fn(secrets) { dict.keys(secrets) |> list.sort(string.compare) })
}

/// Code in every box of the organisation reads its secrets with the Env effect.
pub fn set_secret(
  context: storage.Context,
  name: String,
  value: String,
) -> Result(Nil, Reason) {
  box.set_secret(context, name, value)
}

pub fn delete_secret(
  context: storage.Context,
  name: String,
) -> Result(Nil, Reason) {
  box.delete_secret(context, name)
}

/// Start an unbounded terminal.
/// Every terminal belongs to exactly one box. Starting a terminal without selecting a box creates an unnamed box.
/// POST /terminals
pub fn start_terminal(context: storage.Context) -> Result(Terminal, Reason) {
  use root <- result.try(box.files(context, file_system.empty()))
  use created <- result.try(
    create_unnamed_box(context, root)
    |> result.map_error(fn(reason) {
      case reason {
        FilesystemError(reason) -> box.Failed(reason)
        DatabaseError(reason) -> box.query_failed(reason)
      }
    }),
  )
  terminal.start(context, created.entity_id)
}

/// Start a terminal on a box
/// POST /box_/:box_id/terminals
pub fn start_terminal_in_box(
  context: storage.Context,
  box_id: String,
) -> Result(Terminal, Reason) {
  terminal.start(context, box_id)
}

/// The terminals of a box, oldest first, terminals made for a chat are not listed.
pub fn terminals(
  context: storage.Context,
  box_id: String,
) -> Result(List(Terminal), Reason) {
  use _ <- result.try(box.latest(context, box_id))
  storage.list_terminals(context, box_id)
  |> box.stored
}

/// The most recent terminals of the organisation's boxes, terminals in unnamed boxes are listed if `unnamed` is true.
pub fn recent_terminals(
  context: storage.Context,
  limit: Int,
  unnamed: Bool,
) -> Result(List(terminal.Listed), Reason) {
  terminal.recent(context, limit, unnamed)
}

pub fn get_terminal(
  context: storage.Context,
  id: String,
) -> Result(Terminal, Reason) {
  terminal.find(context, id)
}

/// Every entry in the terminal's journal, with the time it was recorded in microseconds.
pub fn history(
  context: storage.Context,
  id: String,
) -> Result(List(#(Int, Entry)), Reason) {
  use found <- result.try(get_terminal(context, id))
  terminal.history(context, found)
}

/// Run code in the terminal, it has the variables of the earlier submissions until the terminal is cleared.
/// A terminal processes one submission at a time.
pub fn submit(
  context: Context,
  id: String,
  input: Input,
) -> Result(Outcome, Reason) {
  use found <- result.try(get_terminal(context.storage, id))
  terminal.send(context, found, input)
}

/// Stop any work a terminal is currently doing.
/// This commits an event into the terminal history so it is not restarted
pub fn halt_terminal(context: Context, id: String) -> Result(Nil, Reason) {
  use found <- result.try(get_terminal(context.storage, id))
  terminal.halt(context, found)
}

/// Forget the variables of the submissions so far.
pub fn clear_terminal(context: Context, id: String) -> Result(Nil, Reason) {
  use found <- result.try(get_terminal(context.storage, id))
  terminal.clear(context, found)
}

/// A new terminal in the same box with a copy of the history, both continue from it independently.
pub fn fork_terminal(
  context: storage.Context,
  id: String,
) -> Result(Terminal, Reason) {
  use found <- result.try(get_terminal(context, id))
  terminal.fork(context, found)
}

/// What a terminal runs code for, a person or schedule, or a chat's tool call or code sent to it.
pub type For =
  terminal.For

/// Run code as the only submission of a terminal made for it, such as for an agent's tool call.
/// A chat's call has one terminal, so a call that already ran is finished in it rather than run again.
pub fn run_once(
  context: Context,
  box_id: String,
  for: For,
  code: String,
) -> Result(#(Terminal, Outcome), Reason) {
  use made <- result.try(
    case terminal.create(context.storage, box_id, for), for {
      Ok(made), _ -> Ok(made)
      // The call already has its terminal.
      Error(_), terminal.Call(Some(chat), call) ->
        terminal.for_call(context.storage, chat, call)
      Error(reason), _ -> Error(reason)
    },
  )
  use outcome <- result.map(terminal.once(context, made, code))
  #(made, outcome)
}

/// The terminals made for a chat, with the tool call each ran if it ran one.
pub fn chat_terminals(
  context: storage.Context,
  chat: String,
) -> Result(List(#(Terminal, Option(String))), Reason) {
  storage.chat_terminals(context, chat)
  |> box.stored
}

/// Halt a terminal made for a chat, see `halt_terminal`.
pub fn halt(context: Context, made: Terminal) -> Result(Nil, Reason) {
  terminal.halt(context, made)
}

/// The organisation a box is in, found from the box's id alone, such as for an artifact or a box set in the configuration.
pub fn box_organisation(
  conn: pog.Connection,
  box_id: String,
) -> Result(String, Reason) {
  case box.stored(storage.box_organisation(conn, box_id)) {
    Ok(Some(organisation)) -> Ok(organisation)
    Ok(None) -> Error(box.Missing)
    Error(reason) -> Error(reason)
  }
}

// The box at a revision.
fn at(context: storage.Context, ref: Pointer) {
  box.at(context, ref.id, ref.sequence)
}

fn public(box: compute_context.Revision) -> Box {
  Box(name: box.name, pointer: Pointer(box.id, box.sequence), root: box.root)
}
