//// Conversations in chat channels, such as Discord channels, are durable chats in a box.
////
//// Each channel is bound to one chat, the binding is stored so the conversation continues after a restart.
//// A new channel gets a chat with the configured llm in the configured box.
//// Messages from a channel are handled one at a time in the order they arrived, by the channel's worker.
//// Text is sent to the chat and code, such as a fenced block, runs in a terminal of the chat's own.

import cloud/assistance/chat
import cloud/assistance/context.{type Context}
import cloud/compute
import cloud/compute/box
import cloud/serial
import cloud/service.{type System}
import cloud/storage/data.{type Chat}
import gleam/erlang/process
import gleam/result

pub type Channels {
  Channels(
    // The organisation of the box new channels have their chat in.
    context: Context,
    box: String,
    llm: String,
    workers: serial.Registry(Nil),
  )
}

/// What a channel sends.
pub type Input {
  /// A message for the chat's llm.
  Text(String)
  /// Code to run in the box.
  Code(String)
}

/// Channels with chats in the box with the id `box`.
pub fn start(
  system: System,
  box: String,
  llm: String,
) -> Result(Channels, String) {
  use organisation <- result.try(
    compute.box_organisation(system.conn, box)
    |> result.replace_error("there is no box " <> box),
  )
  use workers <- result.map(
    serial.start() |> result.replace_error("the workers could not start"),
  )
  Channels(service.assistance(system, organisation), box, llm, workers.data)
}

/// Handle a message from the channel, then reply with the llm's reply or what the code came to.
/// It runs after the channel's earlier messages, this returns before it runs.
pub fn deliver(
  channels: Channels,
  channel: String,
  input: Input,
  reply: fn(Result(compute.Outcome, box.Reason)) -> Nil,
) -> Nil {
  let worker = serial.lookup(channels.workers, channel, fn() { Nil })
  process.send(worker, fn(state) {
    reply({
      use bound <- result.try(chat(channels, channel))
      case input {
        Text(message) ->
          chat.send(channels.context, bound, message)
          |> result.map(fn(replied) { #(replied, []) })
        Code(code) -> chat.run(channels.context, bound, code)
      }
    })
    state
  })
}

/// The chat the channel is bound to, a channel without one is bound to a new chat.
/// The binding is the chat's key, the channel.
pub fn chat(channels: Channels, channel: String) -> Result(Chat, box.Reason) {
  let Channels(context:, box:, llm:, ..) = channels
  case chat.keyed(context, channel) {
    Ok(bound) -> Ok(bound)
    Error(box.Missing) ->
      case chat.bound(context, box, llm, channel) {
        Ok(bound) -> Ok(bound)
        // If another process bound the channel first, its chat is used.
        Error(box.Taken) -> chat.keyed(context, channel)
        Error(reason) -> Error(reason)
      }
    Error(reason) -> Error(reason)
  }
}
