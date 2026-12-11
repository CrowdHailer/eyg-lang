import cloud/compute/validity
import cloud/file_system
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

pub fn stored_root(root) {
  file_system.parse_root(root)
  |> result.replace_error(Failed("Invalid stored filesystem root"))
}

pub fn database_error(error: pog.QueryError) -> BoxError {
  Failed(string.inspect(error))
}

/// Merge the files changed from `base` with the box's `current` files.
pub fn merge(context, base, ours, current) {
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

/// Files are valid when every module in them is.
pub fn check(context, hub, root) {
  use errors <- result.try(
    validity.check(context, root, hub) |> result.map_error(Failed),
  )
  case errors {
    [] -> Ok(Nil)
    _ -> Error(Invalid(errors))
  }
}
