import cloud/assistance
import cloud/assistance/chat as assistant
import cloud/compute
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/helpers
import cloud/llm
import cloud/storage
import cloud/storage/data/providers
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import ogre/origin
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import reki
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
fn reply(chats, context: storage.Context, chat, message) {
  let assert Ok(Nil) =
    assistant.send(chats, context.organisation, chat, message)
  wait(chats, context.organisation, chat)
}

// The text of the llm's last reply once the chat has replied, or why it failed.
fn wait(chats, organisation, chat) {
  wait_within(chats, organisation, chat, 250)
}

fn wait_within(chats, organisation, chat, attempts) {
  let assert Ok(status) = assistant.status(chats, organisation, chat)
  case status, assistant.messages(chats, organisation, chat, 0) {
    assistant.Status(replying: True, ..), _ if attempts > 0 -> {
      process.sleep(20)
      wait_within(chats, organisation, chat, attempts - 1)
    }
    assistant.Status(replying: True, ..), _ -> panic as "the chat did not reply"
    assistant.Status(failure: Some(reason), ..), _ -> Error(reason)
    _, Ok(messages) ->
      case list.reverse(messages) {
        [chat.AssistantMessage(text:, ..), ..] -> Ok(text)
        _ -> Error("nothing was sent")
      }
    _, Error(reason) -> panic as string.inspect(reason)
  }
}

pub fn reply_to_each_message_test() {
  let #(chats, _terminals, context, box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  assert [chat] == assistant.list(chats, organisation, box)
  // A chat starts without a message.
  assert Error("nothing was sent") == wait(chats, organisation, chat)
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
  assert Ok(assistant.Status(
      replying: False,
      streaming: None,
      failure: None,
      steering: [],
      follow_ups: [],
      notice: None,
    ))
    == assistant.status(chats, organisation, chat)
  let assert Error(terminal.BoxError(box.Invalid(_))) =
    assistant.send(chats, organisation, chat, "")
}

// A message sent while the chat is running code is given to the llm with the result of the code.
pub fn steer_a_chat_while_it_replies_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, organisation, chat, "run:perform Sleep(300)")
  let _ = wait_until_running(terminals, context, 100)
  let assert Ok(Nil) = assistant.send(chats, organisation, chat, "steered")
  let assert Ok(assistant.Status(steering: ["steered"], ..)) =
    assistant.status(chats, organisation, chat)
  assert Ok("steered #2") == wait(chats, organisation, chat)
  let assert Ok([
    chat.UserMessage(..),
    chat.AssistantMessage(..),
    chat.ToolResultMessage(..),
    chat.UserMessage("steered", []),
    chat.AssistantMessage(..),
  ]) = assistant.messages(chats, organisation, chat, 0)
}

// A follow up is sent once the chat has replied.
pub fn follow_up_a_reply_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, organisation, chat, "run:perform Sleep(300)")
  wait_until_running(terminals, context, 100)
  let assert Ok(Nil) = assistant.follow_up(chats, organisation, chat, "after")
  let assert Ok(assistant.Status(steering: [], follow_ups: ["after"], ..)) =
    assistant.status(chats, organisation, chat)
  assert Ok("after #2") == wait(chats, organisation, chat)
  let assert Ok([
    chat.UserMessage(..),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(..),
    chat.AssistantMessage(tool_calls: [], ..),
    chat.UserMessage("after", []),
    chat.AssistantMessage(..),
  ]) = assistant.messages(chats, organisation, chat, 0)
  // A follow up to a chat that is not replying is sent at once.
  assert Ok("again #3")
    == {
      let assert Ok(Nil) =
        assistant.follow_up(chats, organisation, chat, "again")
      wait(chats, organisation, chat)
    }
}

// The llm is told about the box and what the chat's policy gives.
pub fn the_llm_is_told_about_the_box_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(prompt) = reply(chats, context, chat, "system:")
  assert string.contains(prompt, "The working directory is / of a box")
  assert string.contains(prompt, "ReadFile")
}

pub fn the_reply_is_streamed_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) = assistant.send(chats, organisation, chat, "hold:so far")
  let assert assistant.Status(replying: True, failure: None, ..) =
    streamed(chats, organisation, chat, "so far", 100)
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

fn file(context, box, path) {
  let assert Ok(#(_, _, root)) = box.head(context, box)
  let assert Ok(path) = mfs.path(path)
  storage.run(context, mfs.read(root, path))
}

pub fn reply_after_running_tool_calls_test() {
  let #(chats, terminals, context, box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let message = "run:" <> write_a <> "\n---\n" <> read_a
  let assert Ok(reply) = reply(chats, context, chat, message)
  assert string.starts_with(reply, "Ok(")
  let assert Ok([
    chat.UserMessage(sent, []),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(..),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(text: result, ..),
    chat.AssistantMessage(text: finished, tool_calls: [], ..),
  ]) = assistant.messages(chats, organisation, chat, 0)
  assert sent == message
  assert reply == result && reply == finished
  assert Ok(Ok(<<"a">>)) == file(context, box, "/a.txt")
  // Each call ran in a terminal of its own.
  let codes =
    ephemeral.list(terminals, organisation, box)
    |> list.flat_map(fn(terminal) {
      let assert Ok(turns) =
        ephemeral.turns(terminals, organisation, terminal, 0)
      list.map(turns, fn(turn) { turn.code })
    })
  assert [read_a, write_a] == list.sort(codes, string.compare)
}

// Every effect passes, except the time which is always 0.
const fixed_time =
  "let pass = (lift) -> { Pass(lift) }
{append_file: pass, create_key: pass, cwd: pass, delete_file: pass, env: pass, exec: pass, exit: pass, fetch: pass, flip: pass, make_directory: pass, now: (_) -> { Mock(0) }, random: pass, read_directory: pass, read_file: pass, sleep: pass, standard_error: pass, standard_in: pass, standard_out: pass, write_file: pass}"

// The llm's code has the access the chat's policy gives when the code runs.
pub fn tool_calls_run_with_the_latest_policy_of_the_chat_test() {
  let #(chats, _terminals, context, box_id, start) = setup()
  helpers.write_file(context, box_id, "/_box/policies/open", fixed_time)
  let assert Ok(chat) = start("test")
  assert Ok("0") == reply(chats, context, chat, "run:perform Now({})")
  helpers.write_file(
    context,
    box_id,
    "/_box/policies/open",
    helpers.open_policy,
  )
  let assert Ok(now) = reply(chats, context, chat, "run:perform Now({})")
  assert now != "0"
  // The chat fails without a policy to tell the llm about.
  helpers.write_file(context, box_id, "/_box/policies/open", "{")
  let assert Error(reason) = reply(chats, context, chat, "run:perform Now({})")
  assert string.starts_with(reason, "The policy open does not parse")
}

pub fn every_call_of_a_completion_runs_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok("Ok({})\n3")
    == reply(chats, context, chat, "all:" <> write_a <> "\n---\n!int_add(1, 2)")
}

pub fn code_that_does_not_check_is_returned_to_the_llm_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(reply) = reply(chats, context, chat, "run:!int_add(1, \"a\")")
  assert reply != ""
}

pub fn a_reply_that_fails_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(origin) = origin.from_string("http://localhost:1")
  let missing = provider.Ollama(ollama.Config(origin:, api_key: None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("missing", missing))
  let assert Ok(chat) = start("missing")
  let assert Error(reason) = reply(chats, context, chat, "hello")
  assert string.starts_with(reason, "request to http://localhost:1/")
  let assert Ok(assistant.Status(replying: False, failure: Some(_), ..)) =
    assistant.status(chats, context.organisation, chat)
  // A busy provider is asked once more.
  let assert Ok(chat) = start("test")
  assert Error("Provider returned HTTP 503.")
    == reply(chats, context, chat, "busy:")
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
    == assistant.send(chats, context.organisation, "missing", "hello")
  assert [] == assistant.list(chats, context.organisation, box)
  // Another organisation does not see the chat.
  let assert Ok(chat) = start("test")
  assert Error(terminal.WorkerMissing) == assistant.status(chats, "other", chat)
}

pub fn stop_a_chat_running_a_tool_call_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, organisation, chat, "run:perform Sleep(5000)")
  let terminal = wait_until_running(terminals, context, 100)
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: None,
    notice: Some("stopped"),
    ..,
  )) = assistant.stop(chats, organisation, chat)
  // The code was halted.
  assert Ok(Some(ephemeral.Turn("perform Sleep(5000)", Some(Error("halted")))))
    == ephemeral.wait(terminals, organisation, terminal, 1000)
  // The llm is told the outcome of the call is unknown, and the chat replies to the next message.
  let assert Ok([
    _,
    _,
    chat.ToolResultMessage(text: "Interrupted; outcome unknown", ..),
  ]) = assistant.messages(chats, organisation, chat, 0)
  assert Ok("again #2") == reply(chats, context, chat, "again")
  let assert Ok(assistant.Status(notice: None, ..)) =
    assistant.status(chats, organisation, chat)
}

pub fn stop_after_the_same_error_three_times_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let fail = "!int_add(1, \"a\")"
  let message = "run:" <> string.join([fail, fail, fail, "1"], "\n---\n")
  let _ = reply(chats, context, chat, message)
  let assert Ok(assistant.Status(
    replying: False,
    notice: Some("Same error three times"),
    ..,
  )) = assistant.status(chats, organisation, chat)
  // The calls that returned are kept.
  let assert Ok(messages) = assistant.messages(chats, organisation, chat, 0)
  assert 3
    == list.count(messages, fn(message) {
      case message {
        chat.ToolResultMessage(..) -> True
        _ -> False
      }
    })
}

pub fn stop_a_chat_streaming_a_reply_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) = assistant.send(chats, organisation, chat, "hold:so far")
  streamed(chats, organisation, chat, "so far", 100)
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: None,
    notice: Some("stopped"),
    ..,
  )) = assistant.stop(chats, organisation, chat)
  // What was streamed is not added.
  let assert Ok([chat.UserMessage(..)]) =
    assistant.messages(chats, organisation, chat, 0)
  assert Ok("again #2") == reply(chats, context, chat, "again")
}

pub fn retry_a_reply_that_failed_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(origin) = origin.from_string("http://localhost:1")
  let missing = provider.Ollama(ollama.Config(origin:, api_key: None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("flaky", missing))
  let assert Ok(chat) = start("flaky")
  let assert Error(_) = reply(chats, context, chat, "hello")
  // The provider is read again for the retry.
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("flaky", llm.start()))
  let assert Ok(assistant.Status(replying: True, failure: None, ..)) =
    assistant.retry(chats, context.organisation, chat)
  assert Ok("hello #1") == wait(chats, context.organisation, chat)
}

// The terminal running a tool call of the chat.
fn wait_until_running(terminals, context: storage.Context, attempts) {
  let organisation = context.organisation
  let running =
    list.find_map(reki.to_list(terminals), fn(entry) {
      let #(#(org, _, id), _) = entry
      case org == organisation, ephemeral.status(terminals, organisation, id) {
        True, Ok(terminal.Status(working: True, ..)) -> Ok(id)
        _, _ -> Error(Nil)
      }
    })
  case running {
    Ok(terminal) -> terminal
    Error(Nil) if attempts > 0 -> {
      process.sleep(20)
      wait_until_running(terminals, context, attempts - 1)
    }
    Error(Nil) -> panic as "the tool call did not run"
  }
}
