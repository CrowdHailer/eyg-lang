//// Assistance provides chats with an llm about a box, built on the compute substrate.
////
//// A chat is a conversation kept in its own journal. The llm's tool calls run as terminals in the chat's box,
//// see `assistance/calls`, and an agent outside the service can send tool calls to run the same way.
//// Like compute, assistance does not check who is asking, every function acts in the organisation of its context,
//// a chat belongs to the organisation of its box.

import cloud/assistance/calls
import cloud/assistance/chat
import cloud/assistance/context.{type Context}
import cloud/assistance/event
import cloud/assistance/live
import cloud/compute
import cloud/storage/data
import gleam/dict
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import overlay/llm/tool

pub type Chat =
  data.Chat

pub type Reason =
  compute.Reason

/// The names of the llms a chat can be with.
pub fn llms(context: Context) -> List(String) {
  dict.keys(context.llms) |> list.sort(string.compare)
}

/// A new chat in the box with the llm configured as `llm`.
pub fn start_chat(
  context: Context,
  box: String,
  llm: String,
) -> Result(Chat, Reason) {
  use _ <- result.try(compute.get_box(context.compute.storage, box))
  chat.start(context, box, llm)
}

/// The chats in the box, oldest first.
pub fn chats(context: Context, box: String) -> Result(List(Chat), Reason) {
  use _ <- result.try(compute.get_box(context.compute.storage, box))
  chat.in_box(context, box)
}

/// The most recent chats of the organisation, those in unnamed boxes are listed if `unnamed` is true.
pub fn recent_chats(
  context: Context,
  limit: Int,
  unnamed: Bool,
) -> Result(List(data.ListedChat), Reason) {
  chat.recent(context, limit, unnamed)
}

pub fn get_chat(context: Context, id: String) -> Result(Chat, Reason) {
  chat.find(context, id)
}

/// Every entry in the chat's journal, with the time it was recorded in microseconds.
pub fn history(
  context: Context,
  id: String,
) -> Result(List(#(Int, event.Entry)), Reason) {
  use found <- result.try(get_chat(context, id))
  chat.history(context, found)
}

/// Send a message and wait for the llm's reply.
/// A message sent while the chat is replying is part of that reply, which answers both.
pub fn send(
  context: Context,
  id: String,
  message: String,
) -> Result(Result(String, String), Reason) {
  use found <- result.try(get_chat(context, id))
  chat.send(context, found, message)
}

/// Add a message without waiting for a reply.
/// If the chat is replying the message is added after the tool calls that are running.
pub fn add(
  context: Context,
  id: String,
  message: String,
) -> Result(Nil, Reason) {
  use found <- result.try(get_chat(context, id))
  chat.add(context, found, message)
}

/// Stop the chat replying, tool calls that are running are halted in their terminals.
pub fn cancel(context: Context, id: String) -> Result(Nil, Reason) {
  use found <- result.try(get_chat(context, id))
  chat.cancel(context, found)
}

/// The completion the chat's llm is writing, as much as has arrived.
pub fn arriving(context: Context, id: String) -> Result(live.Arriving, Reason) {
  use found <- result.map(get_chat(context, id))
  live.arriving(context.live, found.id)
}

/// The terminals made for the chat's tool calls, with the call each ran.
pub fn terminals(
  context: Context,
  id: String,
) -> Result(List(#(compute.Terminal, option.Option(String))), Reason) {
  use found <- result.try(get_chat(context, id))
  chat.terminals(context, found)
}

/// Run tool calls from an agent outside the service, each in a terminal of its own in the box, at the same time.
pub fn run_tool_calls(
  context: Context,
  box: String,
  calls: List(tool.Call),
) -> Result(List(calls.Returned), Reason) {
  use _ <- result.map(compute.get_box(context.compute.storage, box))
  calls.run(context, box, None, calls)
}
