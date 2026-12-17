import cloud/assistance
import cloud/assistance/chat as assistant
import cloud/compute
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/helpers
import cloud/llm
import cloud/storage
import cloud/storage/data/chats as events
import cloud/storage/data/providers
import gleam/dict
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import ogre/origin
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/llm/tool
import unixfs/mfs

const write_a =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read_a = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

fn setup() {
  let context = helpers.context()
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("test", llm.start()))
  let assert Ok(box) = compute.create_named_box(context, "home")
  helpers.write_file(
    context,
    box.id,
    "/_box/policies/open",
    helpers.open_policy,
  )
  let chats = helpers.registry()
  let terminals = helpers.registry()
  let start = fn(provider) {
    assistant.start(
      chats,
      terminals,
      box.id,
      provider,
      "test",
      "open",
      context,
      helpers.hub(),
    )
  }
  #(chats, terminals, context, box.id, start)
}

// Send the message and wait for the reply.
fn reply(chats, terminals, context: storage.Context, chat, message) {
  let assert Ok(Nil) =
    assistant.send(chats, terminals, context, helpers.hub(), chat, message)
  let assert Ok(reply) =
    assistant.wait(chats, terminals, context, helpers.hub(), chat, 5000)
  reply
}

pub fn reply_to_one_message_at_a_time_test() {
  let #(chats, terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok([chat]) == assistant.list(context, box)
  // A chat starts without a message.
  assert Ok(Error("nothing was sent"))
    == assistant.wait(chats, terminals, context, helpers.hub(), chat, 1000)
  assert Ok("hello there #1")
    == reply(chats, terminals, context, chat, "hello there")
  assert Ok("again #2") == reply(chats, terminals, context, chat, "again")
  let assert Ok([
    chat.UserMessage("hello there", []),
    chat.AssistantMessage(text: "hello there #1", tool_calls: [], ..),
    chat.UserMessage("again", []),
    chat.AssistantMessage(text: "again #2", tool_calls: [], ..),
  ]) = assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)
  // Messages are read from an offset.
  let assert Ok([chat.AssistantMessage(text: "again #2", ..)]) =
    assistant.messages(chats, terminals, context, helpers.hub(), chat, 3)
  assert Ok(assistant.Status(
      replying: False,
      streaming: None,
      terminal: None,
      failure: None,
    ))
    == assistant.status(chats, terminals, context, helpers.hub(), chat)

  let assert Ok(Nil) =
    assistant.send(chats, terminals, context, helpers.hub(), chat, "hold:wait")
  assert Error(terminal.Busy)
    == assistant.send(chats, terminals, context, helpers.hub(), chat, "also")
}

pub fn the_reply_is_streamed_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(
      chats,
      terminals,
      context,
      helpers.hub(),
      chat,
      "hold:so far",
    )
  let assert assistant.Status(replying: True, failure: None, ..) =
    streamed(chats, terminals, context, chat, "so far", 100)
}

// The status once the text has been streamed.
fn streamed(chats, terminals, context, chat, text, attempts) {
  let assert Ok(status) =
    assistant.status(chats, terminals, context, helpers.hub(), chat)
  case status.streaming == Some(text) {
    True -> status
    False if attempts > 0 -> {
      process.sleep(20)
      streamed(chats, terminals, context, chat, text, attempts - 1)
    }
    False -> panic as "the text was not streamed"
  }
}

fn file(context, box, path) {
  let assert Ok(#(_, _, root)) = box.head(context, box)
  let assert Ok(path) = mfs.path(path)
  storage.run(context, mfs.read(root, path))
}

pub fn reply_after_running_tool_calls_test() {
  let #(chats, terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  let message = "run:" <> write_a <> "\n---\n" <> read_a
  let assert Ok(reply) = reply(chats, terminals, context, chat, message)
  assert string.starts_with(reply, "Ok(")
  let assert Ok([
    chat.UserMessage(sent, []),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(..),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(text: result, ..),
    chat.AssistantMessage(text: finished, tool_calls: [], ..),
  ]) = assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)
  assert sent == message
  assert reply == result && reply == finished
  assert Ok(Ok(<<"a">>)) == file(context, box, "/a.txt")
  // Each call ran in a terminal of its own, the status has the last.
  let assert Ok(assistant.Status(
    terminal: Some(terminal),
    replying: False,
    failure: None,
    ..,
  )) = assistant.status(chats, terminals, context, helpers.hub(), chat)
  let assert Ok([ephemeral.Turn(code:, ..)]) =
    ephemeral.turns(terminals, context.organisation, terminal, 0)
  assert code == read_a
  assert 2 == list.length(ephemeral.list(terminals, context.organisation, box))
}

// Every effect passes, except the time which is always 0.
const fixed_time =
  "let pass = (lift) -> { Pass(lift) }
{append_file: pass, cwd: pass, delete_file: pass, env: pass, fetch: pass, flip: pass, make_directory: pass, now: (_) -> { Mock(0) }, random: pass, read_directory: pass, read_file: pass, sleep: pass, standard_error: pass, standard_out: pass, write_file: pass}"

// The llm's code has the access the chat's policy gives when the code runs.
pub fn tool_calls_run_with_the_latest_policy_of_the_chat_test() {
  let #(chats, terminals, context, box_id, start) = setup()
  helpers.write_file(context, box_id, "/_box/policies/open", fixed_time)
  let assert Ok(chat) = start("test")
  assert Ok("0")
    == reply(chats, terminals, context, chat, "run:perform Now({})")
  helpers.write_file(
    context,
    box_id,
    "/_box/policies/open",
    helpers.open_policy,
  )
  let assert Ok(now) =
    reply(chats, terminals, context, chat, "run:perform Now({})")
  assert now != "0"
  // The llm is told why there is no policy to run its code with.
  helpers.write_file(context, box_id, "/_box/policies/open", "{")
  let assert Ok(reply) =
    reply(chats, terminals, context, chat, "run:perform Now({})")
  assert string.starts_with(reply, "The policy open does not parse")
}

pub fn every_call_of_a_completion_runs_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok("Ok({})\n3")
    == reply(
      chats,
      terminals,
      context,
      chat,
      "all:" <> write_a <> "\n---\n!int_add(1, 2)",
    )
}

pub fn code_that_does_not_check_is_returned_to_the_llm_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(reply) =
    reply(chats, terminals, context, chat, "run:!int_add(1, \"a\")")
  assert reply != ""
}

pub fn a_reply_that_fails_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(origin) = origin.from_string("http://localhost:1")
  let missing = provider.Ollama(ollama.Config(origin:, api_key: None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("missing", missing))
  let assert Ok(chat) = start("missing")
  let assert Error(_) = reply(chats, terminals, context, chat, "hello")
  let assert Ok(assistant.Status(replying: False, failure: Some(_), ..)) =
    assistant.status(chats, terminals, context, helpers.hub(), chat)
}

pub fn chats_are_with_a_provider_in_a_box_test() {
  let #(chats, terminals, context, box, start) = setup()
  let start_with = fn(box, policy) {
    assistant.start(
      chats,
      terminals,
      box,
      "test",
      "test",
      policy,
      context,
      helpers.hub(),
    )
  }
  let assert Error(terminal.BoxError(box.Invalid(_))) = start("other")
  let assert Error(terminal.BoxError(box.Missing)) =
    start_with("missing", "open")
  // The policy is loaded when the chat starts.
  let assert Error(terminal.BoxError(box.Invalid(_))) = start_with(box, "other")
  assert Error(terminal.WorkerMissing)
    == assistant.send(
      chats,
      terminals,
      context,
      helpers.hub(),
      "missing",
      "hello",
    )
  assert Ok([]) == assistant.list(context, box)
  // Another organisation does not see the chat.
  let assert Ok(chat) = start("test")
  let other =
    storage.Context(..context, organisation: helpers.organisation("other"))
  assert Error(terminal.WorkerMissing)
    == assistant.status(chats, terminals, other, helpers.hub(), chat)
}

pub fn cancel_a_chat_waiting_for_a_tool_call_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(
      chats,
      terminals,
      context,
      helpers.hub(),
      chat,
      "run:perform Sleep(5000)",
    )
  let waiting = process.new_subject()
  process.spawn(fn() {
    process.send(
      waiting,
      assistant.wait(chats, terminals, context, helpers.hub(), chat, 5000),
    )
  })
  let terminal = wait_until_running(terminals, context, chat, chats, 100)
  let assert Ok(assistant.Status(
    replying: False,
    failure: Some("cancelled"),
    ..,
  )) = assistant.cancel(chats, terminals, context, helpers.hub(), chat)
  assert Ok(Ok(Error("cancelled"))) == process.receive(waiting, 1000)
  // The code was halted.
  assert Ok(Some(ephemeral.Turn("perform Sleep(5000)", Some(Error("halted")))))
    == ephemeral.wait(terminals, context.organisation, terminal, 1000)
  // The llm is told the call was cancelled, and the chat replies to the next message.
  let assert Ok([_, _, chat.ToolResultMessage(text: "cancelled", ..)]) =
    assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)
  assert Ok("again #2") == reply(chats, terminals, context, chat, "again")
}

pub fn cancel_a_chat_streaming_a_reply_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(
      chats,
      terminals,
      context,
      helpers.hub(),
      chat,
      "hold:so far",
    )
  streamed(chats, terminals, context, chat, "so far", 100)
  assert Ok(assistant.Status(
      replying: False,
      streaming: None,
      terminal: None,
      failure: Some("cancelled"),
    ))
    == assistant.cancel(chats, terminals, context, helpers.hub(), chat)
  // What was streamed is not added.
  let assert Ok([chat.UserMessage(..)]) =
    assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)
  assert Ok("again #2") == reply(chats, terminals, context, chat, "again")
}

// The terminal running the chat's tool call.
fn wait_until_running(
  terminals,
  context: storage.Context,
  chat,
  chats,
  attempts,
) {
  let organisation = context.organisation
  let assert Ok(assistant.Status(terminal:, ..)) =
    assistant.status(chats, terminals, context, helpers.hub(), chat)
  let running = case terminal {
    Some(terminal) ->
      case ephemeral.status(terminals, organisation, terminal) {
        Ok(terminal.Status(working: True, ..)) -> Ok(terminal)
        _ -> Error(Nil)
      }
    None -> Error(Nil)
  }
  case running {
    Ok(terminal) -> terminal
    Error(Nil) if attempts > 0 -> {
      process.sleep(20)
      wait_until_running(terminals, context, chat, chats, attempts - 1)
    }
    Error(Nil) -> panic as "the tool call did not run"
  }
}

pub fn chats_are_kept_after_a_restart_test() {
  let #(chats, terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok("hello #1") == reply(chats, terminals, context, chat, "hello")
  let assert Ok(messages) =
    assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)

  // The workers of the service that restarted.
  let chats = helpers.registry()
  let terminals = helpers.registry()
  assert Ok(messages)
    == assistant.messages(chats, terminals, context, helpers.hub(), chat, 0)
  assert Ok([chat]) == assistant.list(context, box)
  assert Ok("again #2") == reply(chats, terminals, context, chat, "again")
  // The events are recorded in order.
  let assert Ok([
    #(_, events.Started(provider: "test", model: "test", policy: "open", ..)),
    #(_, events.Sent("hello")),
    #(_, events.Replied(..)),
    #(_, events.Sent("again")),
    #(_, events.Replied(..)),
  ]) = storage.chat_history(context, chat)
}

// The chat runs code with the policy it was started with, as it is when the code runs.
pub fn the_policy_is_kept_after_a_restart_test() {
  let #(chats, terminals, context, box_id, start) = setup()
  let assert Ok(chat) = start("test")
  helpers.write_file(context, box_id, "/_box/policies/open", fixed_time)
  assert Ok("0")
    == reply(chats, terminals, context, chat, "run:perform Now({})")
  let chats = helpers.registry()
  let terminals = helpers.registry()
  assert Ok("0")
    == reply(chats, terminals, context, chat, "run:perform Now({})")
}

pub fn continue_a_reply_after_a_restart_test() {
  let #(_chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  // The message was recorded but the service stopped before the llm was asked.
  let assert Ok([#(started, _)]) = storage.chat_history(context, chat)
  let assert Ok(_) =
    storage.append_chat_event(
      context,
      events.Sent("hello"),
      chat,
      Some(started),
    )

  let chats = helpers.registry()
  let terminals = helpers.registry()
  assert Ok(Ok("hello #1"))
    == assistant.wait(chats, terminals, context, helpers.hub(), chat, 5000)
  // A failed or cancelled reply is not continued.
  let assert Ok(Nil) =
    assistant.send(
      chats,
      terminals,
      context,
      helpers.hub(),
      chat,
      "hold:waiting",
    )
  let assert Ok(_) =
    assistant.cancel(chats, terminals, context, helpers.hub(), chat)
  let chats = helpers.registry()
  let terminals = helpers.registry()
  let assert Ok(assistant.Status(
    replying: False,
    failure: Some("cancelled"),
    ..,
  )) = assistant.status(chats, terminals, context, helpers.hub(), chat)
}

pub fn tool_calls_are_not_run_again_after_a_restart_test() {
  let #(_chats, _terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  // The service stopped while the call ran.
  let call = tool.Call("first", tool.FunctionCall("run", dict.new()))
  let completion = chat.Completion("", "", [call])
  let assert Ok(history) = storage.chat_history(context, chat)
  let assert Ok(#(previous, _)) = list.last(history)
  let assert Ok(sent) =
    storage.append_chat_event(
      context,
      events.Sent("run:" <> write_a),
      chat,
      Some(previous),
    )
  let assert Ok(_) =
    storage.append_chat_event(
      context,
      events.Replied(completion),
      chat,
      Some(sent.seq),
    )

  let chats = helpers.registry()
  let terminals = helpers.registry()
  // The llm is told the call did not return, and answers with that result.
  assert Ok(Ok("the service stopped before the call returned"))
    == assistant.wait(chats, terminals, context, helpers.hub(), chat, 5000)
  let assert Ok(Error(_)) = file(context, box, "/a.txt")
}
