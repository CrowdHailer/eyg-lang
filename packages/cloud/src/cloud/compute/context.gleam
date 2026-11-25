//// The context Compute works in, the running system as one organisation uses it.
//// It is defined below the modules of Compute so that they can all use it, `cloud/compute` is the face of Compute.

import cloud/compute/execute
import cloud/serial
import cloud/storage
import eyg/hub/cache
import gleam/dict.{type Dict}
import gleam/option.{type Option}
import multiformats/cid/v1
import ogre/origin
import touch_grass/source

pub type Context {
  Context(
    // The organisation's events and blocks.
    storage: storage.Context,
    // The process for each box, all changes to a box are made by it.
    boxes: serial.Registry(Revision),
    // The hub that package references are resolved by, and the packages fetched from it.
    origin: origin.Origin,
    cache: cache.Cache(source.Location),
  )
}

/// A box at one of its revisions, the sequence of the box's file system event.
/// A box with no file system events is at revision 0 and its files are empty.
pub type Revision {
  Revision(id: String, name: Option(String), sequence: Int, root: v1.Cid)
}

/// The state code runs with in the organisation, its files are the organisation's blocks.
pub fn state(context: Context, secrets: Dict(String, String)) -> execute.State {
  execute.State(
    origin: context.origin,
    cache: context.cache,
    secrets:,
    blobs: context.storage.blobs,
    pins: dict.new(),
  )
}
