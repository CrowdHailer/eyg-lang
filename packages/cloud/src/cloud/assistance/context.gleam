//// The context Assistance works in, Compute's context with the llms and the chats that are running.
//// It is defined below the modules of Assistance so that they can all use it, `cloud/assistance` is the face of Assistance.

import cloud/assistance/live
import cloud/compute
import cloud/serial
import gleam/dict.{type Dict}
import overlay/llm/provider

pub type Context {
  Context(
    // A chat's tool calls run in terminals of its box.
    compute: compute.Context,
    // The process for each chat, it replies to one message at a time.
    chats: serial.Registry(Nil),
    // The llms a chat can be with, by name, the chats of every organisation can use them.
    llms: Dict(String, provider.Llm),
    // What chats are doing now that is not recorded, such as a completion as it arrives.
    live: live.Live,
  )
}
