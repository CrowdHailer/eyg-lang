//// Conversations in chat channels, such as Discord channels, are chats and terminals in a box.
////
//// A channel's chat and terminal are named after the channel, so a conversation continues after a restart.
//// Text is sent to the channel's chat, which starts with the configured llm in the configured box.
//// Code, such as a fenced block, is submitted to the channel's terminal, so it keeps the scope of earlier code.

import cloud/assistance
import cloud/compute
import cloud/compute/box
import gleam/option.{type Option, None, Some}
import gleam/result
import pog

pub type Channels {
  Channels(
    // In the organisation of the box.
    context: assistance.Context,
    box: String,
    llm: String,
  )
}

/// What a channel sends.
pub type Input {
  /// A message for the chat's llm.
  Text(String)
  /// Code to run in the box.
  Code(String)
}

/// Channels with chats in the box with the id `box`, `in` is Assistance in an organisation.
pub fn new(
  conn: pog.Connection,
  in: fn(String) -> assistance.Context,
  box: String,
  llm: String,
) -> Result(Channels, String) {
  use organisation <- result.map(
    compute.box_organisation(conn, box)
    |> result.replace_error("there is no box " <> box),
  )
  Channels(in(organisation), box, llm)
}

/// Handle a message from the channel.
/// Returns the llm's reply or what the code returned,
/// there is no reply to a message sent while the chat was replying, the message is part of that reply.
pub fn deliver(
  channels: Channels,
  channel: String,
  input: Input,
) -> Result(Option(Result(String, String)), box.BoxError) {
  let Channels(context:, box:, llm:) = channels
  let id = "channel:" <> channel
  case input {
    Text(message) ->
      case assistance.start_named_chat(context, box, id, llm, message) {
        Error(box.Outdated) ->
          assistance.send(context, id, message)
          |> result.map(fn(sent) {
            case sent {
              assistance.Replied(reply) -> Some(reply)
              assistance.Added -> None
            }
          })
        started -> result.map(started, Some)
      }
    Code(code) -> {
      let assistance.Context(storage:, terminals:, ..) = context
      // The channel's terminal is attached when the first code is sent to it,
      // later code is sent after the terminal's last event.
      use cursor <- result.try(
        case compute.attach_named_terminal(storage, box, id) {
          Ok(compute.Pointer(sequence:, ..)) -> Ok(sequence)
          Error(box.Outdated) ->
            compute.terminal_transcript(storage, id)
            |> result.map(fn(transcript) { transcript.cursor })
          Error(reason) -> Error(reason)
        },
      )
      // Code that could not run, such as code that does not type check, replies with the reason.
      case compute.run_code(terminals, storage, id, cursor, code) {
        Ok(compute.Ran(outcome:, ..)) -> Ok(Some(outcome))
        Error(reason) -> Ok(Some(Error(assistance.describe(reason))))
      }
    }
  }
}
