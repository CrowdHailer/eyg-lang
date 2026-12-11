//// What is happening in chats now and is not recorded, such as a completion as it arrives.
//// It is kept in a process and lost when the service stops, the journal of a chat is what is kept.

import gleam/dict.{type Dict}
import gleam/erlang/process.{type Subject}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result

/// The thinking and text of a completion so far.
pub type Arriving {
  Arriving(thinking: String, text: String)
}

/// Nothing is arriving.
pub const nothing = Arriving("", "")

pub opaque type Message {
  Show(chat: String, arriving: Arriving)
  Clear(chat: String)
  Get(chat: String, reply: Subject(Arriving))
}

/// The process is named, so it is the same after it is restarted by its supervisor.
pub opaque type Live {
  Live(name: process.Name(Message))
}

type State {
  State(texts: Dict(String, Arriving))
}

/// Call this once when the service starts and start the process with `supervised`.
pub fn new() -> Live {
  Live(process.new_name("live"))
}

pub fn supervised(live: Live) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() { start_named(live) })
}

/// Start the process linked to the caller, such as for a test.
pub fn start() -> Result(Live, actor.StartError) {
  let live = new()
  start_named(live) |> result.replace(live)
}

fn start_named(live: Live) {
  actor.new(State(dict.new()))
  |> actor.named(live.name)
  |> actor.on_message(handle)
  |> actor.start
  |> result.map(fn(started) { actor.Started(..started, data: Nil) })
}

fn handle(state: State, message) {
  case message {
    Show(chat, text) ->
      actor.continue(State(texts: dict.insert(state.texts, chat, text)))
    Clear(chat) -> actor.continue(State(texts: dict.delete(state.texts, chat)))
    Get(chat, reply) -> {
      process.send(reply, dict.get(state.texts, chat) |> result.unwrap(nothing))
      actor.continue(state)
    }
  }
}

/// The completion the chat is receiving.
pub fn show(live: Live, chat: String, arriving: Arriving) -> Nil {
  process.send(process.named_subject(live.name), Show(chat, arriving))
}

pub fn clear(live: Live, chat: String) -> Nil {
  process.send(process.named_subject(live.name), Clear(chat))
}

/// What the chat has received so far, nothing if it is not receiving a completion.
pub fn arriving(live: Live, chat: String) -> Arriving {
  process.call(process.named_subject(live.name), 5000, Get(chat, _))
}
