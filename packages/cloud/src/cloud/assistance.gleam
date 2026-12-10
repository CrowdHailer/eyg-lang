//// Assistance provides chats with an llm about a box, built on Compute.
////
//// A chat starts with the first message sent to it, its events are the chat events in `cloud/storage/data`.
//// The llm's tool calls run at the same time, each as the only code of a terminal in the box,
//// the terminal's id is made from the chat and the call.
////
//// A chat has no process. Whoever sends a message to a chat that has replied to every message
//// asks the llm and runs its tool calls until the chat has replied again.
//// Each event is appended after the event it follows, so an event recorded at the same time
//// makes the replier read the chat again: a completion asked for before a message was sent is asked for again,
//// a message sent while tool calls run is added to the chat after their results.
//// A chat that stopped replying, such as when the service restarted, continues after it is cancelled.

import cloud/assistance/conversation
import cloud/assistance/live
import cloud/assistance/stream
import cloud/compute
import cloud/compute/box
import cloud/compute/terminal
import cloud/overlay
import cloud/storage
import cloud/storage/data
import cloud/storage/data/chats
import gleam/bool
import gleam/dict.{type Dict}
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import ogre/origin
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/tool
import youid/uuid

pub type Context {
  Context(
    storage: storage.Context,
    hub: origin.Origin,
    // The terminals the llm's tool calls run in.
    terminals: terminal.Terminals,
    // The llms a chat can be with, by name.
    llms: Dict(String, provider.Llm),
    // The completions arriving now, they are not recorded.
    live: live.Live,
  )
}

/// The names of the llms a chat can be with.
pub fn llms(context: Context) -> List(String) {
  dict.keys(context.llms) |> list.sort(string.compare)
}

/// Start a chat in the box with the llm by sending it a message, and wait for the reply.
/// Returns the chat's id and the llm's reply or why there is none.
pub fn start_chat(
  context: Context,
  box_id: String,
  llm: String,
  message: String,
) -> Result(#(String, Result(String, String)), box.BoxError) {
  let chat_id = uuid.to_string(uuid.v4())
  use reply <- result.map(start_named_chat(
    context,
    box_id,
    chat_id,
    llm,
    message,
  ))
  #(chat_id, reply)
}

/// Start a chat with the id `chat_id`, as `start_chat` does.
/// It is `Outdated` if a chat with the id has started.
pub fn start_named_chat(
  context: Context,
  box_id: String,
  chat_id: String,
  llm: String,
  message: String,
) -> Result(Result(String, String), box.BoxError) {
  use <- bool.guard(
    !dict.has_key(context.llms, llm),
    Error(box.Invalid(["No llm is configured as " <> llm])),
  )
  use _ <- result.try(
    storage.get_box(context.storage, box_id)
    |> stored
    |> result.try(option.to_result(_, box.Missing)),
  )
  use _ <- result.try(
    data.ChatStarted(chat_id:, box_id:, llm:, message:)
    |> storage.append_event(context.storage, _, None)
    |> stored,
  )
  reply(context, chat_id)
}

/// The chats started in the box, the most recently started first.
pub fn chats(
  context: Context,
  box_id: String,
) -> Result(List(String), box.BoxError) {
  storage.box_chats(context.storage, box_id) |> stored
}

/// A chat's box, its llm and its events, oldest first. The first message is in the first event.
pub type Chat {
  Chat(box: String, llm: String, events: List(chats.Event))
}

pub fn get_chat(
  context: Context,
  chat_id: String,
) -> Result(Chat, box.BoxError) {
  use #(_, chat) <- result.map(read(context, chat_id))
  chat
}

/// What happened to a message.
pub type Sent {
  /// The chat had replied to every message, this is its reply to the message.
  Replied(Result(String, String))
  /// The chat was replying, the message is part of that reply.
  Added
}

/// Send a message to the chat.
pub fn send(
  context: Context,
  chat_id: String,
  message: String,
) -> Result(Sent, box.BoxError) {
  use replying <- result.try(
    append(context, chat_id, fn(events) {
      Ok(#(conversation.replying(events), [data.MessageSent(chat_id, message)]))
    }),
  )
  case replying {
    True -> Ok(Added)
    False -> reply(context, chat_id) |> result.map(Replied)
  }
}

/// Stop the chat replying. Tool calls that are running are cancelled,
/// the files that tool calls committed are kept.
pub fn cancel(context: Context, chat_id: String) -> Result(Nil, box.BoxError) {
  use pending <- result.try(
    append(context, chat_id, fn(events) {
      let cancelled = data.ChatCancelled(chat_id)
      case conversation.next(events) {
        conversation.Idle(_) -> Ok(#([], []))
        conversation.Ask(_) -> Ok(#([], [cancelled]))
        conversation.Call(pending) -> {
          let returned =
            list.map(pending, fn(call) {
              data.ToolCallReturned(chat_id, call.id, Error("cancelled"))
            })
          Ok(#(pending, list.append(returned, [cancelled])))
        }
      }
    }),
  )
  list.each(pending, fn(call: tool.Call) {
    let _ =
      compute.halt_terminal(
        context.terminals,
        context.storage,
        terminal_id(chat_id, call.id),
      )
    Nil
  })
  Ok(Nil)
}

/// The events of the chat, oldest first, each with when it was recorded in microseconds since the Unix epoch.
pub fn timeline(
  context: Context,
  chat_id: String,
) -> Result(List(#(Int, chats.Event)), box.BoxError) {
  use timeline <- result.try(
    storage.chat_timeline(context.storage, chat_id) |> stored,
  )
  case timeline {
    [] -> Error(box.Missing)
    _ -> Ok(timeline)
  }
}

/// The completion the chat's llm is writing, as much as has arrived.
pub fn arriving(context: Context, chat_id: String) -> live.Arriving {
  live.arriving(context.live, chat_id)
}

/// The terminal a chat's tool call runs in.
pub fn terminal_id(chat_id: String, call: String) -> String {
  "chat:" <> chat_id <> ":" <> call
}

// Ask the llm and run its tool calls until the chat has replied to every message.
fn reply(context: Context, chat_id: String) {
  use #(_, chat) <- result.try(read(context, chat_id))
  case conversation.next(chat.events) {
    conversation.Idle(reply) -> Ok(reply)
    conversation.Ask(history) -> {
      let replied = list.count(chat.events, is_reply)
      let event = ask(context, chat_id, chat.llm, history, replied)
      // The chat changed while the llm was asked, read it again.
      use _ <- result.try(
        append(context, chat_id, fn(events) {
          case events == chat.events {
            True -> Ok(#(Nil, [event]))
            False -> Ok(#(Nil, []))
          }
        }),
      )
      reply(context, chat_id)
    }
    conversation.Call(pending) -> {
      let returned = run_calls(context, chat_id, chat.box, pending)
      // Calls that were cancelled while they ran are not recorded again.
      use _ <- result.try(
        append(context, chat_id, fn(events) {
          let pending = case conversation.next(events) {
            conversation.Call(pending) ->
              list.map(pending, fn(call) { call.id })
            _ -> []
          }
          list.filter(returned, fn(event) {
            let assert data.ToolCallReturned(call:, ..) = event
            list.contains(pending, call)
          })
          |> fn(events) { Ok(#(Nil, events)) }
        }),
      )
      reply(context, chat_id)
    }
  }
}

fn is_reply(event) {
  case event {
    chats.Replied(..) -> True
    _ -> False
  }
}

// A completion is streamed so its text can be shown as it arrives, only the completion is recorded.
fn ask(context: Context, chat_id, llm, history, replied) {
  case dict.get(context.llms, llm) {
    Error(Nil) ->
      data.CompletionFailed(chat_id, "the llm " <> llm <> " is not configured")
    Ok(llm) -> {
      let show = fn(completion: chat.Completion(_)) {
        live.Arriving(completion.thinking, completion.content)
        |> live.show(context.live, chat_id, _)
      }
      let completed =
        stream.complete(llm, overlay.box_context(context.hub), history, show)
      live.clear(context.live, chat_id)
      case completed {
        Ok(completion) ->
          data.CompletionReceived(chat_id, named(completion, replied))
        Error(reason) -> data.CompletionFailed(chat_id, reason)
      }
    }
  }
}

// Each tool call needs an id of its own in the chat, it names its terminal.
// Some llms, such as Ollama's, give none, so calls without one are named by the completion and their place in it.
fn named(completion: chat.Completion(tool.Call), replied: Int) {
  let prefix = "call-" <> int.to_string(replied) <> "-"
  let tool_calls =
    list.index_map(completion.tool_calls, fn(call: tool.Call, i) {
      case call.id {
        "" -> tool.Call(..call, id: prefix <> int.to_string(i))
        _ -> call
      }
    })
  chat.Completion(..completion, tool_calls:)
}

// The calls run at the same time, their results are in the order of the calls.
fn run_calls(context: Context, chat_id, box_id, calls: List(tool.Call)) {
  let reply = process.new_subject()
  list.each(calls, fn(call) {
    process.spawn(fn() {
      process.send(reply, #(call.id, run_call(context, chat_id, box_id, call)))
    })
  })
  let returned =
    list.filter_map(calls, fn(_) {
      // A call can make slow requests.
      process.receive(reply, 3_600_000)
    })
  list.map(calls, fn(call: tool.Call) {
    list.key_find(returned, call.id)
    |> result.unwrap(Error("the call timed out"))
    |> data.ToolCallReturned(chat_id, call.id, _)
  })
}

fn run_call(context: Context, chat_id, box_id, call: tool.Call) {
  let tool.Call(id, tool.FunctionCall(name, arguments)) = call
  case agent.cast_tool_call(name, arguments) {
    Error(reason) -> Error(agent.describe_failure(reason, name, arguments))
    Ok(agent.Run(code)) -> {
      let terminal = terminal_id(chat_id, id)
      let outcome = {
        use compute.Pointer(sequence:, ..) <- result.try(
          compute.attach_named_terminal(context.storage, box_id, terminal)
          |> result.map_error(fn(reason) { describe(terminal.BoxError(reason)) }),
        )
        compute.run_code(
          context.terminals,
          context.storage,
          terminal,
          sequence,
          code,
        )
        |> result.map_error(describe)
      }
      case outcome {
        Ok(compute.Ran(outcome:, ..)) -> outcome
        Error(reason) -> Error(reason)
      }
    }
  }
}

// Why the code of a tool call did not run, as the llm is told it.
/// Why code could not run in a terminal, as told to the llm.
pub fn describe(reason: terminal.Error) -> String {
  case reason {
    terminal.BoxError(box.Outdated) -> "the call has already run"
    terminal.BoxError(box.Invalid(errors)) -> string.join(errors, "\n")
    terminal.CodeError(reason) -> reason
    reason -> string.inspect(reason)
  }
}

// The chat and the last sequence of its events.
fn read(context: Context, chat_id) {
  use history <- result.try(
    storage.chat_history(context.storage, chat_id) |> stored,
  )
  case history {
    [#(_, chats.Started(box_id:, llm:, ..)), ..] -> {
      let last =
        list.last(history) |> result.map(fn(r) { r.0 }) |> result.unwrap(0)
      Ok(#(last, Chat(box_id, llm, list.map(history, fn(r) { r.1 }))))
    }
    _ -> Error(box.Missing)
  }
}

// Append the events `decide` returns for the chat's events after the last event read.
// If another event was recorded first the chat is read and decided again.
fn append(context: Context, chat_id, decide) {
  use #(last, chat) <- result.try(read(context, chat_id))
  use #(returned, events) <- result.try(decide(chat.events))
  case record(context, events, last) {
    Ok(Nil) -> Ok(returned)
    Error(box.Outdated) -> append(context, chat_id, decide)
    Error(reason) -> Error(reason)
  }
}

fn record(context: Context, events, last) {
  case events {
    [] -> Ok(Nil)
    [event, ..events] -> {
      use recorded <- result.try(
        storage.append_event(context.storage, event, Some(last)) |> stored,
      )
      record(context, events, recorded.seq)
    }
  }
}

fn stored(result) {
  case result {
    Ok(value) -> Ok(value)
    Error(error) ->
      case data.is_conflict(error) {
        True -> Error(box.Outdated)
        False -> Error(box.Failed(string.inspect(error)))
      }
  }
}
