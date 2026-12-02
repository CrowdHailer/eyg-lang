//// A chat with an llm about a box. Each chat has a process that replies to the messages sent to it,
//// one turn at a time, and records everything it does in the chat's journal, see `cloud/assistance/event`.
////
//// The llm's tool calls run as terminals in the box at the same time, see `cloud/assistance/calls`.
//// When they have all returned their results are recorded and the llm is asked again.
//// A message sent while the tool calls run is recorded at once and added to the chat after their results.
////
//// If the process stops the chat continues from its journal the next time it is used.
//// A completion that was not recorded is asked for again, completions have no effect outside the chat.
//// A tool call that was running is finished in its terminal, its code is not run twice.

import cloud/assistance/calls
import cloud/assistance/context.{type Context, Context}
import cloud/assistance/event.{type Entry}
import cloud/assistance/live
import cloud/assistance/stream
import cloud/compute
import cloud/compute/box.{stored}
import cloud/compute/context as compute_context
import cloud/compute/terminal
import cloud/overlay
import cloud/serial
import cloud/storage
import cloud/storage/data.{type Chat, Chat}
import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/pair
import gleam/result
import gleam/string
import overlay/llm/chat
import overlay/llm/tool

/// A new chat in the box with the llm configured as `llm`.
pub fn start(
  context: Context,
  box: String,
  llm: String,
) -> Result(Chat, box.Reason) {
  use Nil <- result.try(case dict.has_key(context.llms, llm) {
    True -> Ok(Nil)
    False -> Error(box.Invalid(["No llm is configured as " <> llm]))
  })
  let id = box.new_id()
  let organisation = context.compute.storage.organisation
  data.ChatStarted(chat_id: id, box_id: box, llm:)
  |> storage.append_event(context.compute.storage, _, None)
  |> stored
  |> result.replace(Chat(organisation:, id:, box:, llm:))
}

/// A new chat in the box bound to `key`, which identifies what it belongs to outside the service,
/// such as a Discord channel. The key is taken if another chat has it.
pub fn bound(
  context: Context,
  box: String,
  llm: String,
  key: String,
) -> Result(Chat, box.Reason) {
  use context <- box.optimistically(context)
  use context <- transaction(context)
  // The registry is read before the key, a key bound since makes the binding conflict.
  use previous <- result.try(
    stored(storage.chat_registry_version(context.compute.storage)),
  )
  use Nil <- result.try(case keyed(context, key) {
    Ok(_) -> Error(box.Taken)
    Error(box.Missing) -> Ok(Nil)
    Error(reason) -> Error(reason)
  })
  use chat <- result.try(start(context, box, llm))
  data.ChatBound(key:, chat_id: chat.id)
  |> storage.append_event(context.compute.storage, _, previous)
  |> stored
  |> result.replace(chat)
}

// Run `then` in a transaction, an error from it rolls the transaction back.
fn transaction(context: Context, then) {
  let Context(compute: inner, ..) = context
  box.transaction(inner.storage, fn(storage) {
    then(
      Context(..context, compute: compute_context.Context(..inner, storage:)),
    )
  })
}

pub fn find(context: Context, id: String) -> Result(Chat, box.Reason) {
  storage.get_chat(context.compute.storage, id)
  |> found
}

/// The chats in the box, oldest first.
pub fn in_box(context: Context, box: String) -> Result(List(Chat), box.Reason) {
  stored(storage.list_chats(context.compute.storage, box))
}

/// The chat with the key.
pub fn keyed(context: Context, key: String) -> Result(Chat, box.Reason) {
  storage.keyed_chat(context.compute.storage, key)
  |> found
}

fn found(result) {
  case stored(result) {
    Ok(Some(chat)) -> Ok(chat)
    Ok(None) -> Error(box.Missing)
    Error(reason) -> Error(reason)
  }
}

/// The most recent chats in the boxes of the organisation, with the name of the box if it has one.
/// Chats in unnamed boxes are left out unless `unnamed` is true.
pub fn recent(
  context: Context,
  limit: Int,
  unnamed: Bool,
) -> Result(List(data.ListedChat), box.Reason) {
  storage.recent_chats(context.compute.storage, limit, unnamed)
  |> stored
}

/// Send a message to the chat and wait for the llm's reply.
/// A message sent while the chat is replying is part of that reply, which answers both.
pub fn send(
  context: Context,
  chat: Chat,
  message: String,
) -> Result(Result(String, String), box.Reason) {
  use Nil <- result.try(append(context, chat, [event.Sent(message)]))
  reply(context, chat)
}

/// Add a message to the chat without waiting for a reply.
/// If the chat is replying the message is added after the tool calls that are running.
pub fn add(
  context: Context,
  chat: Chat,
  message: String,
) -> Result(Nil, box.Reason) {
  append(context, chat, [event.Sent(message)])
}

/// Reply to every message sent to the chat, in the chat's process, which replies to one at a time.
/// It is the chat's last reply if there is nothing to reply to.
pub fn reply(
  context: Context,
  chat: Chat,
) -> Result(Result(String, String), box.Reason) {
  serial.lookup(context.chats, chat.id, fn() { Nil })
  |> serial.call(3_600_000, fn(_) { #(Nil, continue(context, chat)) })
  |> result.replace_error(box.Stopped)
  |> result.flatten
}

/// Run code sent to the chat, such as a fenced block in a Discord message, in a terminal of its own.
pub fn run(
  context: Context,
  chat: Chat,
  code: String,
) -> Result(compute.Outcome, box.Reason) {
  compute.run_once(context.compute, chat.box, terminal.Sent(chat.id), code)
  |> result.map(pair.second)
}

// Ask the llm and run its tool calls until it has replied to every message.
fn continue(context: Context, chat: Chat) {
  use entries <- result.try(entries(context, chat))
  case event.next(entries) {
    event.Idle(reply) -> Ok(reply)
    event.Ask(history) -> {
      let replied =
        list.count(entries, fn(entry) {
          case entry {
            event.Replied(..) -> True
            _ -> False
          }
        })
      use entry <- result.try(ask(context, chat, history, replied))
      use Nil <- result.try(append(context, chat, [entry]))
      continue(context, chat)
    }
    event.Call(pending) -> {
      let returned = calls.run(context, chat.box, Some(chat.id), pending)
      let entries =
        list.map(returned, fn(returned) {
          event.Returned(returned.call, returned.result)
        })
      use Nil <- result.try(append(context, chat, entries))
      continue(context, chat)
    }
  }
}

// A completion is streamed so its text can be shown as it arrives, only the completion is recorded.
fn ask(context: Context, chat: Chat, history: chat.History, replied: Int) {
  case dict.get(context.llms, chat.llm) {
    Error(Nil) ->
      Ok(event.Failed("the llm " <> chat.llm <> " is not configured"))
    Ok(llm) -> {
      let provider = overlay.box_context(context.compute.origin)
      let show = fn(completion: chat.Completion(_)) {
        live.Arriving(completion.thinking, completion.content)
        |> live.show(context.live, chat.id, _)
      }
      let completed = stream.complete(llm, provider, history, show)
      live.clear(context.live, chat.id)
      Ok(case completed {
        Ok(completion) -> event.Replied(named(completion, replied))
        Error(reason) -> event.Failed(reason)
      })
    }
  }
}

// Each tool call needs an id of its own in the chat, it has a terminal and a result.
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

/// Stop the chat replying and record that it was cancelled, so it does not continue.
/// Tool calls that are running are cancelled in their terminals, changes that were merged are kept.
pub fn cancel(context: Context, chat: Chat) -> Result(Nil, box.Reason) {
  let process = serial.lookup(context.chats, chat.id, fn() { Nil })
  case process.subject_owner(process) {
    Ok(pid) -> {
      let monitor = process.monitor(pid)
      process.kill(pid)
      let _ =
        process.new_selector()
        |> process.select_specific_monitor(monitor, fn(_) { Nil })
        |> process.selector_receive(5000)
      Nil
    }
    Error(Nil) -> Nil
  }
  use entries <- result.try(entries(context, chat))
  case event.next(entries) {
    event.Idle(_) -> Ok(Nil)
    event.Ask(_) -> append(context, chat, [event.Cancelled])
    event.Call(pending) -> {
      use running <- result.try(compute.chat_terminals(
        context.compute.storage,
        chat.id,
      ))
      list.each(running, fn(running) {
        let #(terminal, call) = running
        case list.any(pending, fn(pending) { Some(pending.id) == call }) {
          True -> {
            let _ = compute.halt(context.compute, terminal)
            Nil
          }
          False -> Nil
        }
      })
      list.map(pending, fn(call) { event.Returned(call.id, Error("cancelled")) })
      |> list.append([event.Cancelled])
      |> append(context, chat, _)
    }
  }
}

/// Every entry in the chat's journal, with the time it was recorded in microseconds.
pub fn history(
  context: Context,
  chat: Chat,
) -> Result(List(#(Int, Entry)), box.Reason) {
  use recorded <- result.try(
    stored(storage.chat_entries(context.compute.storage, chat.id)),
  )
  list.try_map(recorded, fn(recorded) {
    let #(at, entry) = recorded
    json.parse(entry, event.decoder())
    |> result.map(fn(entry) { #(at, entry) })
    |> result.map_error(fn(reason) { box.Failed(string.inspect(reason)) })
  })
}

pub fn entries(
  context: Context,
  chat: Chat,
) -> Result(List(Entry), box.Reason) {
  history(context, chat)
  |> result.map(list.map(_, fn(entry) { entry.1 }))
}

/// The terminals of the chat, by the tool call they ran if they ran one.
pub fn terminals(
  context: Context,
  chat: Chat,
) -> Result(List(#(data.Terminal, Option(String))), box.Reason) {
  compute.chat_terminals(context.compute.storage, chat.id)
}

// The chat and people sending messages both append, one that conflicts appends again after the other.
fn append(context: Context, chat: Chat, entries: List(Entry)) {
  list.try_each(entries, fn(entry) {
    use context <- box.optimistically(context)
    data.ChatRecorded(chat_id: chat.id, entry:)
    |> storage.append_after_latest(context.compute.storage, _)
    |> stored
    |> result.replace(Nil)
  })
}
