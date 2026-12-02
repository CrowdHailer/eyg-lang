//// The running service, the bounded contexts and the API share it.

import cloud/assistance/context as assistance
import cloud/assistance/live
import cloud/compute/context as compute
import cloud/compute/execute
import cloud/config
import cloud/serial
import cloud/storage
import eyg/hub/cache
import gleam/dict.{type Dict}
import gleam/option.{type Option}
import ogre/origin
import overlay/llm/provider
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
    // The process for each terminal, it runs one turn at a time and keeps the variables of its turns,
    // they are found again when the process starts.
    terminals: serial.Registry(Option(execute.Scope)),
    // The process for each chat, it replies to one message at a time.
    chats: serial.Registry(Nil),
    // The hub that package references are resolved by, and the packages fetched from it.
    origin: origin.Origin,
    cache: cache.Cache(source.Location),
    // The source of the policy for code run in terminals, each turn records the policy it ran with.
    policy: String,
    // The llms a chat can be with, by name, the chats of every organisation can use them.
    llms: Dict(String, provider.Llm),
    // What chats are doing now that is not recorded, such as a completion as it arrives.
    live: live.Live,
  )
}

/// The events and blocks of one organisation.
pub fn storage(system: System, organisation: String) -> storage.Context {
  storage.new(system.conn, organisation, system.bucket)
}

/// The system as Compute uses it in one organisation.
pub fn compute(system: System, organisation: String) -> compute.Context {
  let System(boxes:, terminals:, origin:, cache:, policy:, ..) = system
  compute.Context(
    storage: storage(system, organisation),
    boxes:,
    terminals:,
    origin:,
    cache:,
    policy:,
  )
}

/// The system as Assistance uses it in one organisation.
pub fn assistance(system: System, organisation: String) -> assistance.Context {
  assistance.Context(
    compute: compute(system, organisation),
    chats: system.chats,
    llms: system.llms,
    live: system.live,
  )
}
