import cloud/compute/validity
import cloud/storage
import cloud/storage/data/box
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import ogre/origin
import pog
import simplifile
import unixfs/mfs

/// A box and its filesystem revision. Sequence 0 is the empty starting state.
pub type Pointer {
  Pointer(id: String, sequence: Option(Int))
}

pub type BoxError {
  Missing
  Conflict
  Outdated
  Invalid(List(String))
  Failed(String)
}

/// Fetch the latest revision to a boxes file system.
/// This returns an option of a revision.
/// A box that has been named but never had a file operation will always
pub fn latest(context, id) -> Result(Option(box.Revision), BoxError) {
  use found <- result.try(
    storage.get_box(context, id) |> result.map_error(database_error),
  )
  case found {
    Some(box.Box(seq: None, root: None, ..)) -> Ok(None)
    Some(box.Box(seq: Some(seq), root: Some(root), ..)) ->
      Ok(Some(box.Revision(seq, root)))
    Some(_) -> Error(Failed("Invalid stored filesystem revision"))
    None -> Error(Missing)
  }
}

pub fn head(context, id) {
  use revision <- result.try(latest(context, id))
  case revision {
    Some(box.Revision(seq:, root:)) -> {
      use dir <- result.try(
        storage.run(context, mfs.get(root)) |> result.map_error(Failed),
      )
      Ok(#(Some(seq), Some(root), dir))
    }
    None -> Ok(#(None, None, mfs.Directory([])))
  }
}

/// The files of a box at a revision, which may be behind its latest revision.
/// No sequence is the empty directory of a box.
pub fn at(context, id, sequence) {
  case sequence {
    None -> {
      use _ <- result.try(latest(context, id))
      Ok(#(None, None, mfs.Directory([])))
    }
    Some(seq) -> {
      use revision <- result.try(
        storage.get_box_revision(context, id, seq)
        |> result.map_error(database_error),
      )
      case revision {
        Some(box.Revision(seq:, root:)) -> {
          use dir <- result.try(
            storage.run(context, mfs.get(root)) |> result.map_error(Failed),
          )
          Ok(#(Some(seq), Some(root), dir))
        }
        None -> Error(Missing)
      }
    }
  }
}

pub fn edit_file_at(
  context: storage.Context,
  hub: origin.Origin,
  ref: Pointer,
  action: fn(mfs.Entry) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)),
) -> Result(_, BoxError) {
  use base <- result.try(at(context, ref.id, ref.sequence))
  do_edit_file(context, hub, ref.id, base, action)
}

pub fn edit_file_latest(
  context: storage.Context,
  hub: origin.Origin,
  box_id: String,
  action: fn(mfs.Entry) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)),
) -> Result(_, BoxError) {
  use base <- result.try(head(context, box_id))
  do_edit_file(context, hub, box_id, base, action)
}

/// Publish a root computed from a base read with `head`,
/// merging any revisions published since the base was read.
pub fn publish_root(
  context: storage.Context,
  hub: origin.Origin,
  box_id: String,
  base: #(Option(Int), Option(v1.Cid), mfs.Entry),
  root: mfs.Entry,
) -> Result(_, BoxError) {
  do_edit_file(context, hub, box_id, base, fn(_) { mfs.Done(Ok(root)) })
}

fn do_edit_file(
  context: storage.Context,
  hub: origin.Origin,
  box_id: String,
  base: #(Option(Int), Option(v1.Cid), mfs.Entry),
  action: fn(mfs.Entry) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)),
) -> Result(_, BoxError) {
  // box.at calls the Blob store

  use prepared <- result.try(
    storage.run(context, {
      use updated <- mfs.then(action(base.2))
      use updated <- mfs.try(updated)
      use stored <- mfs.Put(updated)
      mfs.Done(Ok(stored.cid))
    })
    |> result.map_error(Failed),
  )
  use ours <- result.try(
    result.map_error(prepared, fn(error) {
      Invalid([simplifile.describe_error(error)])
    }),
  )

  publish_revision(context, hub, box_id, base.1, ours, publish_attempts)
}

const publish_attempts = 10

/// Save a new revision to a boxs file system.
/// The base is the Cid that was originally worked from.
/// Ours is the vid of the new file system
/// 
/// The attempts is how many times it will retry in the case of concurrent updates
/// Note: a conflict only happens if a separate process writes during the reconcilliation process.
/// Merging of concurrent changes since the base was read is already handled.
pub fn publish_revision(
  context: storage.Context,
  hub: origin.Origin,
  box_id: String,
  base: Option(v1.Cid),
  ours: v1.Cid,
  attempts: Int,
) -> Result(box.Revision, BoxError) {
  use head <- result.try(latest(context, box_id))
  let current = option.map(head, fn(head) { head.root })
  use root <- result.try(merge(context, base, ours, current))

  case head {
    // TODO test if no changes then there is no event created
    Some(head) if root == head.root -> Ok(box.Revision(head.seq, root))
    _ -> {
      use Nil <- result.try(check(context, hub, root))
      let previous = option.map(head, fn(head) { head.seq })
      case storage.update_filesystem(context, box_id, previous, root) {
        Ok(row) -> Ok(box.Revision(row.seq, root))
        // Only one event can extend a predecessor. Retry the original edit against the new head.
        Error(pog.ConstraintViolated(constraint: "entity_version_conflict", ..)) ->
          case attempts {
            1 -> Error(Outdated)
            _ -> {
              publish_revision(context, hub, box_id, base, ours, attempts - 1)
            }
          }
        Error(error) -> Error(database_error(error))
      }
    }
  }
}

pub fn check(context, hub, root) {
  use errors <- result.try(
    validity.check(context, root, hub) |> result.map_error(Failed),
  )
  case errors {
    [] -> Ok(Nil)
    _ -> Error(Invalid(errors))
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

pub fn database_error(error: pog.QueryError) -> BoxError {
  Failed(string.inspect(error))
}

pub fn describe(error) {
  case error {
    Invalid(errors) -> string.join(errors, "\n")
    Missing -> "Box not found"
    Conflict -> "Conflicting filesystem changes"
    Outdated -> "Box changed during publication"
    Failed(_) -> "Could not confirm filesystem operation"
  }
}
