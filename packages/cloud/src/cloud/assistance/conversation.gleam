//// What a chat does next and what the llm is told, from the events of the chat, see `cloud/storage/data/chats`.

import cloud/storage/data/chats.{type Event}
import gleam/list
import overlay/agent
import overlay/llm/chat
import overlay/llm/tool

/// What the chat does next, from its events.
pub type Next {
  /// The chat has replied to every message, with the llm's last reply or why the turn ended without one.
  Idle(reply: Result(String, String))
  /// The llm is asked to continue the chat.
  Ask(history: chat.History)
  /// The tool calls of the llm's last completion that have not returned.
  Call(calls: List(tool.Call))
}

pub fn next(events: List(Event)) -> Next {
  let #(reply, asking, pending) =
    list.fold(events, #(Error("nothing was sent"), False, []), fn(acc, event) {
      let #(reply, asking, pending) = acc
      case event {
        chats.Started(..) | chats.Sent(..) -> #(reply, True, pending)
        chats.Replied(completion:) -> #(
          Ok(completion.content),
          completion.tool_calls != [],
          completion.tool_calls,
        )
        chats.Returned(call:, ..) -> #(
          reply,
          asking,
          list.filter(pending, fn(pending: tool.Call) { pending.id != call }),
        )
        chats.Failed(reason:) -> #(Error(reason), False, [])
        chats.Cancelled -> #(Error("cancelled"), False, [])
      }
    })
  case pending, asking {
    [_, ..], _ -> Call(pending)
    [], True -> Ask(history(events))
    [], False -> Idle(reply)
  }
}

/// Whether the chat has a message it has not replied to.
pub fn replying(events: List(Event)) -> Bool {
  case next(events) {
    Idle(_) -> False
    Ask(_) | Call(_) -> True
  }
}

/// The messages sent to the llm and its completions, oldest first.
/// Messages sent while tool calls ran come after the calls' results.
pub fn history(events: List(Event)) -> chat.History {
  let #(history, _, _) =
    list.fold(events, #([], [], []), fn(acc, event) {
      let #(history, pending, held) = acc
      case event {
        chats.Started(message:, ..) | chats.Sent(message:) ->
          case pending {
            [] -> #([chat.UserMessage(message, []), ..history], pending, held)
            _ -> #(history, pending, [message, ..held])
          }
        chats.Replied(completion:) -> #(
          [chat.from_completion(completion), ..history],
          list.map(completion.tool_calls, fn(call) { call.id }),
          held,
        )
        chats.Returned(call: id, result:) -> {
          let text = case result {
            Ok(text) | Error(text) -> agent.tool_result_text(text)
          }
          let history = [chat.ToolResultMessage(id, text, []), ..history]
          case list.filter(pending, fn(pending) { pending != id }) {
            [] -> #(release(held, history), [], [])
            pending -> #(history, pending, held)
          }
        }
        chats.Failed(reason:) -> #(
          [
            chat.UserMessage("The last reply failed.\n" <> reason, []),
            ..release(held, history)
          ],
          [],
          [],
        )
        chats.Cancelled -> #(
          [
            chat.UserMessage("The last reply was cancelled.", []),
            ..release(held, history)
          ],
          [],
          [],
        )
      }
    })
  list.reverse(history)
}

// Held messages are newest first, as is the history.
fn release(held, history) {
  list.fold(list.reverse(held), history, fn(history, message) {
    [chat.UserMessage(message, []), ..history]
  })
}
