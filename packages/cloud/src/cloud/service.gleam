//// The running service, the bounded contexts and the API share it.

import cloud/compute/context as compute
import cloud/config
import cloud/serial
import cloud/storage
import eyg/hub/cache
import ogre/origin
import pog
import touch_grass/source

/// The running system, every organisation shares it.
pub type System {
  System(
    conn: pog.Connection,
    // Blocks are stored in the bucket, in the part of the organisation they belong to.
    bucket: config.S3Bucket,
    // The process for each box, all changes to a box are made by it.
    boxes: serial.Registry(compute.Revision),
    // The hub that package references are resolved by, and the packages fetched from it.
    origin: origin.Origin,
    cache: cache.Cache(source.Location),
  )
}

/// The events and blocks of one organisation.
pub fn storage(system: System, organisation: String) -> storage.Context {
  storage.new(system.conn, organisation, system.bucket)
}

/// The system as Compute uses it in one organisation.
pub fn compute(system: System, organisation: String) -> compute.Context {
  let System(boxes:, origin:, cache:, ..) = system
  compute.Context(
    storage: storage(system, organisation),
    boxes:,
    origin:,
    cache:,
  )
}
