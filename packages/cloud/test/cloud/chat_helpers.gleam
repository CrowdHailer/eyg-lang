//// Chats for tests, with the test server as the llm "test".

import cloud/assistance
import cloud/assistance/context.{type Context, Context}
import cloud/assistance/event
import cloud/compute
import cloud/helpers
import cloud/server
import gleam/dict
import gleam/list

/// A chat with the server in a new box.
pub fn chat(context: Context, server) -> #(Context, assistance.Chat) {
  let llms = dict.from_list([#("test", server.llm(server))])
  let context = Context(..context, llms:)
  let home = helpers.box(context.compute.storage, helpers.unique("home"))
  let assert Ok(made) = assistance.start_chat(context, home.pointer.id, "test")
  #(context, made)
}

pub fn send(context: Context, chat: assistance.Chat, message: String) {
  assistance.send(context, chat.id, message)
}

pub fn add(context: Context, chat: assistance.Chat, message: String) {
  assistance.add(context, chat.id, message)
}

pub fn entries(context: Context, chat: assistance.Chat) -> List(event.Entry) {
  let assert Ok(history) = assistance.history(context, chat.id)
  list.map(history, fn(entry) { entry.1 })
}

/// The file at the path in the chat's box.
pub fn file(context: Context, chat: assistance.Chat, path) {
  let assert Ok(box) = compute.get_box(context.compute.storage, chat.box)
  case compute.read(context.compute.storage, box.pointer, path) {
    Ok(#(_, compute.File(bytes))) -> Ok(bytes)
    _ -> Error(Nil)
  }
}
