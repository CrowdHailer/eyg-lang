import cloud/assistance
import cloud/assistance/chat as assistant
import cloud/compute
import cloud/compute/box
import cloud/compute/terminal
import cloud/helpers
import cloud/llm
import cloud/storage
import cloud/storage/data/providers
import gleam/erlang/process
import gleam/option.{None, Some}
import ogre/origin
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama

fn setup() {
  let context = helpers.context()
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("test", llm.start()))
  let assert Ok(box) = compute.create_named_box(context, "home")
  let chats = helpers.registry()
  let start = fn(provider) {
    assistant.start(chats, box.id, provider, "test", context)
  }
  #(chats, context, box.id, start)
}

// Send the message and wait for the reply.
fn reply(chats, context: storage.Context, chat, message) {
  let assert Ok(Nil) =
    assistant.send(chats, context.organisation, chat, message)
  let assert Ok(reply) = assistant.wait(chats, context.organisation, chat, 5000)
  reply
}

pub fn reply_to_one_message_at_a_time_test() {
  let #(chats, context, box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  assert [chat] == assistant.list(chats, organisation, box)
  // A chat starts without a message.
  assert Ok(Error("nothing was sent"))
    == assistant.wait(chats, organisation, chat, 1000)
  assert Ok("hello there #1") == reply(chats, context, chat, "hello there")
  assert Ok("again #2") == reply(chats, context, chat, "again")
  let assert Ok([
    chat.UserMessage("hello there", []),
    chat.AssistantMessage(text: "hello there #1", tool_calls: [], ..),
    chat.UserMessage("again", []),
    chat.AssistantMessage(text: "again #2", tool_calls: [], ..),
  ]) = assistant.messages(chats, organisation, chat, 0)
  // Messages are read from an offset.
  let assert Ok([chat.AssistantMessage(text: "again #2", ..)]) =
    assistant.messages(chats, organisation, chat, 3)
  assert Ok(assistant.Status(replying: False, streaming: None, failure: None))
    == assistant.status(chats, organisation, chat)

  let assert Ok(Nil) = assistant.send(chats, organisation, chat, "hold:wait")
  assert Error(terminal.Busy)
    == assistant.send(chats, organisation, chat, "also")
}

pub fn the_reply_is_streamed_test() {
  let #(chats, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) = assistant.send(chats, organisation, chat, "hold:so far")
  assert assistant.Status(
      replying: True,
      streaming: Some("so far"),
      failure: None,
    )
    == streamed(chats, organisation, chat, "so far", 100)
}

// The status once the text has been streamed.
fn streamed(chats, organisation, chat, text, attempts) {
  let assert Ok(status) = assistant.status(chats, organisation, chat)
  case status.streaming == Some(text) {
    True -> status
    False if attempts > 0 -> {
      process.sleep(20)
      streamed(chats, organisation, chat, text, attempts - 1)
    }
    False -> panic as "the text was not streamed"
  }
}

pub fn a_reply_that_fails_test() {
  let #(chats, context, _box, start) = setup()
  let assert Ok(origin) = origin.from_string("http://localhost:1")
  let missing = provider.Ollama(ollama.Config(origin:, api_key: None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("missing", missing))
  let assert Ok(chat) = start("missing")
  let assert Error(_) = reply(chats, context, chat, "hello")
  let assert Ok(assistant.Status(replying: False, failure: Some(_), ..)) =
    assistant.status(chats, context.organisation, chat)
}

pub fn chats_are_with_a_provider_in_a_box_test() {
  let #(chats, context, box, start) = setup()
  let assert Error(terminal.BoxError(box.Invalid(_))) = start("other")
  let assert Error(terminal.BoxError(box.Missing)) =
    assistant.start(chats, "missing", "test", "test", context)
  assert Error(terminal.WorkerMissing)
    == assistant.send(chats, context.organisation, "missing", "hello")
  assert [] == assistant.list(chats, context.organisation, box)
  // Another organisation does not see the chat.
  let assert Ok(chat) = start("test")
  assert Error(terminal.WorkerMissing) == assistant.status(chats, "other", chat)
}
