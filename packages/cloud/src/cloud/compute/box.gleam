import cloud/compute/validity
import cloud/storage
import cloud/storage/data
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import ogre/origin
import pog
import unixfs/mfs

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
pub fn latest(context, id) -> Result(Option(data.Revision), BoxError) {
  use found <- result.try(
    storage.get_box(context, id) |> result.map_error(database_error),
  )
  case found {
    Some(data.Box(seq: None, root: None, ..)) -> Ok(None)
    Some(data.Box(seq: Some(seq), root: Some(root), ..)) ->
      Ok(Some(data.Revision(seq, root)))
    Some(_) -> Error(Failed("Invalid stored filesystem revision"))
    None -> Error(Missing)
  }
}

pub fn head(context, id) {
  use revision <- result.try(latest(context, id))
  case revision {
    Some(data.Revision(seq:, root:)) -> {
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
        Some(data.Revision(seq:, root:)) -> {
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
) -> Result(data.Revision, BoxError) {
  use head <- result.try(latest(context, box_id))
  let current = option.map(head, fn(head) { head.root })
  use root <- result.try(merge(context, base, ours, current))

  case head {
    // TODO test if no changes then there is no event created
    Some(head) if root == head.root -> Ok(data.Revision(head.seq, root))
    _ -> {
      use Nil <- result.try(check(context, hub, root))
      let previous = option.map(head, fn(head) { head.seq })
      case storage.update_filesystem(context, box_id, previous, root) {
        Ok(row) -> Ok(data.Revision(row.seq, root))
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
