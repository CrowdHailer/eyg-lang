//// A box is a file system that only moves to a root where all the EYG modules type check.
//// A box belongs to an organisation, with a name it is shared in the organisation, without one it is only reached by its id.

import cloud/compute/context.{type Context, type Revision, Revision, state}
import cloud/compute/validity
import cloud/file_system
import cloud/serial
import cloud/storage
import cloud/storage/data
import gleam/bool
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import pog
import simplifile
import unixfs/mfs
import youid/uuid

pub type Reason {
  Missing
  /// The box name is taken.
  Taken
  /// Files changed by this change were also changed since its base.
  Conflict(paths: List(String))
  Invalid(List(String))
  Failed(String)
  /// The process doing the work stopped before it finished, such as a terminal that was halted.
  Stopped
  /// The version given is not the latest, such as of an organisation's box names.
  Outdated
}

/// The root of a box with no file system events, its block is stored when the box is named.
pub fn empty() -> v1.Cid {
  mfs.identify(mfs.Directory([])).cid
}

/// The box as it is now.
pub fn latest(
  context: storage.Context,
  id: String,
) -> Result(Revision, Reason) {
  stored(storage.get_box(context, id))
  |> result.try(revision)
}

/// The box as it was after its file system event `sequence`, revision 0 is the box before it had any.
pub fn at(
  context: storage.Context,
  id: String,
  sequence: Int,
) -> Result(Revision, Reason) {
  case sequence {
    0 -> {
      use box <- result.map(latest(context, id))
      Revision(..box, sequence: 0, root: empty())
    }
    _ ->
      stored(storage.get_box_at(context, id, sequence))
      |> result.try(revision)
  }
}

fn revision(found: Option(data.Box)) -> Result(Revision, Reason) {
  case found {
    Some(data.Box(id:, name:, seq:, root:, ..)) -> {
      use root <- result.map(case root {
        Some(root) ->
          v1.from_string(root)
          |> result.map(fn(parsed) { parsed.0 })
          |> result.replace_error(Failed("the root of the box is not a CID"))
        None -> Ok(empty())
      })
      Revision(id:, name:, sequence: option.unwrap(seq, 0), root:)
    }
    None -> Error(Missing)
  }
}

/// Name a new box, its files are empty. See `name`.
pub fn create(
  context: storage.Context,
  name: String,
  previous: Option(Int),
) -> Result(data.Row, Reason) {
  use <- named(context, name)
  use _ <- result.try(files(context, file_system.empty()))
  storage.create_box(context, name, previous)
  |> stored
}

/// A new box starting at the root of `from`, with a name. See `name`.
pub fn clone(
  context: storage.Context,
  from: Revision,
  name: String,
  previous: Option(Int),
) -> Result(data.Row, Reason) {
  use <- named(context, name)
  use context <- transaction(context)
  let id = new_id()
  use _ <- result.try(
    storage.update_filesystem(context, id, None, from.root)
    |> stored,
  )
  storage.rename_box(context, id, name, previous)
  |> stored
}

/// A name is lowercase letters, digits and dashes, and is only given once in an organisation.
/// It is added after the event `previous` of the organisation's box names, it is `Outdated` if the names have changed since.
fn named(
  context: storage.Context,
  name: String,
  then,
) -> Result(data.Row, Reason) {
  let allowed = "abcdefghijklmnopqrstuvwxyz0123456789-"
  use <- bool.guard(
    name == ""
      || !list.all(string.to_graphemes(name), string.contains(allowed, _)),
    Error(Invalid(["A box name is lowercase letters, digits and dashes"])),
  )
  use names <- result.try(stored(storage.box_names(context)))
  use <- bool.guard(list.contains(names, name), Error(Taken))
  then()
  |> result.map_error(fn(reason) {
    case reason {
      Failed(reason) if reason == conflicted -> Outdated
      reason -> reason
    }
  })
}

/// The box that a `rename` event names.
pub fn renamed(row: data.Row) -> Result(String, Reason) {
  data.renamed_box(row) |> result.replace_error(Failed("not a box name"))
}

/// The sequence of the latest change to the organisation's box names, a new name is added after it.
pub fn names_version(context: storage.Context) -> Result(Option(Int), Reason) {
  stored(storage.box_registry_version(context))
}

pub fn new_id() -> String {
  uuid.to_string(uuid.v4())
}

/// The secrets of an organisation by name, code in its boxes reads them with the Env effect.
pub fn secrets(
  context: storage.Context,
) -> Result(Dict(String, String), Reason) {
  stored(storage.secrets(context))
  |> result.map(dict.from_list)
}

/// Add a secret to an organisation, or replace the one with the same name.
/// A name is uppercase letters, digits and underscores, as for environment variables.
pub fn set_secret(
  context: storage.Context,
  name: String,
  value: String,
) -> Result(Nil, Reason) {
  let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
  case
    name != ""
    && list.all(string.to_graphemes(name), string.contains(allowed, _))
  {
    False ->
      Error(
        Invalid(["A secret name is uppercase letters, digits and underscores"]),
      )
    True -> {
      use context <- optimistically(context)
      stored(storage.set_secret(context, name, value))
      |> result.replace(Nil)
    }
  }
}

pub fn delete_secret(
  context: storage.Context,
  name: String,
) -> Result(Nil, Reason) {
  use context <- optimistically(context)
  stored(storage.delete_secret(context, name))
  |> result.replace(Nil)
}

/// Run `then` again if another writer extended the same entity first, such as a registry of names.
pub fn optimistically(
  context: c,
  then: fn(c) -> Result(a, Reason),
) -> Result(a, Reason) {
  retry(context, then, 5)
}

fn retry(context, then, attempts) {
  case then(context) {
    Error(Failed(reason)) if reason == conflicted && attempts > 1 ->
      retry(context, then, attempts - 1)
    result -> result
  }
}

const conflicted = "another writer extended the entity first"

/// Make a change to the files in a box, the effect returns the new root.
pub fn change(
  context: Context,
  id: String,
  effect: fn(v1.Cid) -> mfs.Effect(Result(v1.Cid, simplifile.FileError)),
) -> Result(Revision, Reason) {
  use box <- result.try(latest(context.storage, id))
  case files(context.storage, effect(box.root)) {
    Ok(Ok(root)) -> merge(context, id, box.root, root)
    Ok(Error(reason)) -> Error(Invalid([simplifile.describe_error(reason)]))
    Error(reason) -> Error(reason)
  }
}

/// Run file system effects against the organisation's blocks.
pub fn files(
  context: storage.Context,
  effect: mfs.Effect(a),
) -> Result(a, Reason) {
  storage.run(context, effect)
  |> result.map_error(Failed)
}

/// What became of a change, the box is its state after the change, or the state that refused it.
pub type Merged {
  Accepted(Revision)
  Refused(Reason, Revision)
}

/// Merge the changes from `base` to `ours` into the box.
pub fn merge(
  context: Context,
  id: String,
  base: v1.Cid,
  ours: v1.Cid,
) -> Result(Revision, Reason) {
  case merge_with(context, id, base, ours, fn(_, _) { Ok(Nil) }) {
    Ok(Accepted(box)) -> Ok(box)
    Ok(Refused(reason, _)) -> Error(reason)
    Error(reason) -> Error(reason)
  }
}

/// Merge the changes from `base` to `ours` into the box, and record what became of them.
/// `record` records it in the storage it is given, such as the output of a terminal.
/// It runs in the same transaction as the box's event, so either both are recorded or neither is.
/// It also runs when the box refuses the change because it conflicts or does not type check.
///
/// Each box has one process that merges changes one at a time,
/// changes are made away from it and it only merges, type checks and records them.
pub fn merge_with(
  context: Context,
  id: String,
  base: v1.Cid,
  ours: v1.Cid,
  record: fn(Merged, storage.Context) -> Result(Nil, pog.QueryError),
) -> Result(Merged, Reason) {
  use box <- result.try(latest(context.storage, id))
  serial.lookup(context.boxes, id, fn() { box })
  |> serial.call(600_000, fn(held) {
    case commit(context, held, base, ours, record) {
      Ok(#(held, merged)) -> #(held, Ok(merged))
      Error(reason) -> #(held, Error(reason))
    }
  })
  |> result.replace_error(Stopped)
  |> result.flatten
}

fn commit(context: Context, box: Revision, base, ours, record) {
  let checked = {
    use merged <- result.try(case base == box.root {
      True -> Ok(ours)
      False ->
        case files(context.storage, three_way(base, ours, box.root)) {
          Ok(Ok(root)) -> Ok(root)
          Ok(Error(paths)) ->
            Error(
              Conflict(
                list.map(paths, fn(path) { "/" <> string.join(path, "/") }),
              ),
            )
          Error(reason) -> Error(reason)
        }
    })
    case merged == box.root {
      True -> Ok(merged)
      False -> {
        let state = state(context, dict.new())
        case files(context.storage, validity.check(merged, state)) {
          Ok(Ok(#([], _))) -> Ok(merged)
          Ok(Ok(#(errors, _))) -> Error(Invalid(errors))
          Ok(Error(reason)) -> Error(Failed(simplifile.describe_error(reason)))
          Error(reason) -> Error(reason)
        }
      }
    }
  }
  case checked {
    Ok(merged) -> {
      use after <- result.map(
        transaction(context.storage, fn(context) {
          use after <- result.try(case merged == box.root {
            True -> Ok(box)
            // Only the box's process revises it, so the box has not moved since it was held.
            False -> {
              let previous = case box.sequence {
                0 -> None
                sequence -> Some(sequence)
              }
              storage.update_filesystem(context, box.id, previous, merged)
              |> stored
              |> result.map(fn(row) {
                Revision(..box, sequence: row.seq, root: merged)
              })
            }
          })
          use Nil <- result.map(stored(record(Accepted(after), context)))
          after
        }),
      )
      #(after, Accepted(after))
    }
    Error(Failed(_) as reason) -> Error(reason)
    Error(reason) -> {
      use Nil <- result.map(
        transaction(context.storage, fn(context) {
          stored(record(Refused(reason, box), context))
        }),
      )
      #(box, Refused(reason, box))
    }
  }
}

/// Run `then` in a transaction, an error from it rolls the transaction back.
pub fn transaction(context: storage.Context, then) {
  storage.transaction(context, then)
  |> result.map_error(fn(error) {
    case error {
      pog.TransactionRolledBack(reason) -> reason
      pog.TransactionQueryError(reason) -> query_failed(reason)
    }
  })
}

// Merge the change from `base` to `ours` with the change from `base` to `theirs`.
// The files both changes changed are the conflict.
fn three_way(base, ours, theirs) {
  let stored = fn(cid) { Some(mfs.Stored(cid, 0)) }
  use merged <- mfs.then(mfs.merge(stored(base), stored(ours), stored(theirs)))
  case merged {
    Ok(Some(root)) -> mfs.Done(Ok(root.cid))
    _ -> {
      use ours <- mfs.then(mfs.diff(base, ours))
      use theirs <- mfs.then(mfs.diff(base, theirs))
      mfs.Done(Error(list.filter(ours, list.contains(theirs, _))))
    }
  }
}

/// The result of a query, `optimistically` runs again if it conflicted.
pub fn stored(result: Result(a, pog.QueryError)) -> Result(a, Reason) {
  result.map_error(result, query_failed)
}

/// The reason a query failed, `optimistically` runs again on a conflict.
pub fn query_failed(reason: pog.QueryError) -> Reason {
  case data.is_conflict(reason) {
    True -> Failed(conflicted)
    False -> Failed(string.inspect(reason))
  }
}
