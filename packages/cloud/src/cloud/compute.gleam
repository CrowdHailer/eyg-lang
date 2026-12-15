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

import cloud/compute/artifact
import cloud/compute/box
import cloud/compute/terminal
import cloud/storage
import cloud/storage/data
import cloud/storage/data/artifacts
import cloud/storage/data/organisations
import cloud/storage/data/terminals
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import multiformats/cid/v1
import ogre/origin
import pog
import reki
import simplifile
import unixfs
import unixfs/mfs
import youid/uuid

/// A box and its filesystem revision. Sequence 0 is the empty starting state.
pub type Pointer {
  Pointer(id: String, sequence: Option(Int))
}

const publish_attempts = 10

pub fn list_boxes(context: storage.Context) {
  storage.list_boxes(context)
}

/// Create a new named box and return its ID.
pub fn create_named_box(context: storage.Context, name: String) {
  use previous <- result.try(data.organisation_sequence(
    context.conn,
    context.organisation,
  ))
  storage.create_box(context, name, previous)
}

pub fn create_unnamed_box(
  context: storage.Context,
  hub: origin.Origin,
  root: v1.Cid,
) -> Result(organisations.Row, box.BoxError) {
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
  action: fn(mfs.Entry) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)),
) -> Result(_, box.BoxError) {
  // box.at calls the Blob store
  use base <- result.try(box.at(context, ref.id, ref.sequence))
  use prepared <- result.try(
    storage.run(context, {
      use updated <- mfs.then(action(base.2))
      use updated <- mfs.try(updated)
      use stored <- mfs.Put(updated)
      mfs.Done(Ok(stored.cid))
    })
    |> result.map_error(box.Failed),
  )
  use ours <- result.try(
    result.map_error(prepared, fn(error) {
      box.Invalid([simplifile.describe_error(error)])
    }),
  )

  box.publish_revision(context, hub, ref.id, base.1, ours, publish_attempts)
}

pub fn write(
  root: mfs.Entry,
  path: List(mfs.Segment),
  bytes: BitArray,
) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)) {
  use root <- mfs.then(mfs.make_directory_all(root, mfs.parent(path)))
  use root <- mfs.try(root)
  mfs.write(root, path, bytes)
}

/// Publish a directory of the box as an artifact, returns the artifact's id and the directory's path.
/// 
/// Any valid path can be publish it might only become a live artifact later.
pub fn publish_artifact(
  context: storage.Context,
  box_id: String,
  path: List(mfs.Segment),
) -> Result(artifacts.Artifact, box.BoxError) {
  use _revision <- result.try(box.latest(context, box_id))
  let artifact_id = uuid.to_string(uuid.v4())
  data.append_artifact_event(
    context.conn,
    context.organisation,
    artifacts.Published(box_id:, path:),
    artifact_id,
    None,
  )
  |> result.map_error(box.database_error)
  |> result.map(fn(row) {
    artifacts.Artifact(
      organisation: context.organisation,
      id: artifact_id,
      box_id:,
      path:,
      seq: row.seq,
    )
  })
}

/// Stop serving the artifact.
pub fn unpublish_artifact(
  context: storage.Context,
  artifact_id: String,
) -> Result(Nil, box.BoxError) {
  use artifact <- result.try(published_artifact(context.conn, artifact_id))
  use <- bool.guard(
    artifact.organisation != context.organisation,
    Error(box.Missing),
  )
  data.append_artifact_event(
    context.conn,
    context.organisation,
    artifacts.Unpublished,
    artifact_id,
    Some(artifact.seq),
  )
  |> result.map_error(box.database_error)
  |> result.replace(Nil)
}

pub fn published_artifact(
  conn: pog.Connection,
  id: String,
) -> Result(artifacts.Artifact, box.BoxError) {
  use artifact <- result.try(
    data.published_artifact(conn, id) |> result.map_error(box.database_error),
  )
  option.to_result(artifact, box.Missing)
}

/// Resolve the publication on every read so revocation and box edits take effect.
pub fn view_artifact(
  conn,
  bucket,
  artifact_id: String,
  path: List(mfs.Segment),
) -> Result(artifact.File, box.BoxError) {
  use publication <- result.try(published_artifact(conn, artifact_id))

  let context = storage.new(conn, publication.organisation, bucket)
  use #(_, _, root) <- result.try(box.head(context, publication.box_id))
  let path = list.append(publication.path, path)
  case
    storage.run(context, {
      use entry <- mfs.then(mfs.read_entry(root, path))
      use entry <- mfs.try(entry)
      case entry {
        mfs.File(contents:) -> mfs.Done(Ok(artifact.file(path, contents)))
        mfs.Directory(..) -> {
          use contents <- mfs.then(mfs.read(entry, [unixfs.index_html]))
          mfs.Done(result.map(contents, artifact.Page))
        }
      }
    })
  {
    Ok(Ok(file)) -> Ok(file)
    _ -> Error(box.Missing)
  }
}

/// Create a new terminal attached to the given box.
/// No terminal_id is accepted because a terminal can only be attached at creation
pub fn attach_terminal(
  context: storage.Context,
  box_id: String,
) -> Result(Pointer, box.BoxError) {
  use _revision <- result.try(box.latest(context, box_id))
  let terminal_id = uuid.to_string(uuid.v4())
  let event = terminals.Attached(box_id:)
  case
    data.append_terminal_event(
      context.conn,
      context.organisation,
      event,
      terminal_id,
      None,
    )
  {
    Ok(row) -> Ok(Pointer(terminal_id, sequence: Some(row.seq)))
    Error(reason) -> Error(box.database_error(reason))
  }
}

/// Start a terminal on a box
/// POST /box_/:box_id/terminals
pub fn submit_code(
  registry: reki.Registry(String, terminal.Message),
  context: storage.Context,
  hub: origin.Origin,
  terminal_id: String,
  cursor: Int,
  code: String,
) -> Result(Int, terminal.Error) {
  terminal.submit_code(registry, context, hub, terminal_id, cursor, code)
}

/// Stop any work a terminal is currently doing.
/// This commits an event into the terminal history so it is not restarted
pub fn halt_terminal(
  registry: reki.Registry(String, terminal.Message),
  context: storage.Context,
  hub: origin.Origin,
  terminal_id: String,
) -> Result(terminal.Status, terminal.Error) {
  terminal.halt(registry, context, hub, terminal_id)
}
