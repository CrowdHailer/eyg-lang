import cloud/compute/file_system
import cloud/compute/validity
import cloud/storage
import cloud/storage/data
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import pog
import unixfs/mfs

pub type BoxError {
  Missing
  Conflict
  Outdated
  Invalid(List(String))
  Failed(String)
}

pub type Snapshot {
  Snapshot(seq: Int, root: v1.Cid)
}

pub fn latest(context, id) -> Result(Option(Snapshot), BoxError) {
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

pub fn publish_revision(context, hub, id, base, ours, attempts) {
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

pub fn stored_root(root) {
  file_system.parse_root(root)
  |> result.replace_error(Failed("Invalid stored filesystem root"))
}

pub fn database_error(error: pog.QueryError) -> BoxError {
  Failed(string.inspect(error))
}
