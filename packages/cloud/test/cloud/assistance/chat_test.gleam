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
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import ogre/origin
import overlay/agent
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
  let chats = restarted()
  let start = fn(provider) {
    assistant.start(box.id, provider, "test", "open", context)
  }
  #(chats, chats.terminals, context, box.id, start)
}

// The workers of chats and terminals, they are new when the service restarts.
fn restarted() {
  assistant.Chats(helpers.registry(), helpers.registry(), helpers.hub())
}

// The text of the llm's last reply once the chat has replied, or why it failed.
fn wait(chats, context, chat) {
  wait_within(chats, context, chat, 250)
}

fn wait_within(chats, context, chat, attempts) {
  let assert Ok(status) = assistant.status(chats, context, chat)
  case status, assistant.messages(chats, context, chat, 0) {
    assistant.Status(replying: True, ..), _ if attempts > 0 -> {
      process.sleep(20)
      wait_within(chats, context, chat, attempts - 1)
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

// Send the message and wait for the reply.
fn reply(chats, context: storage.Context, chat, message) {
  let assert Ok(Nil) = assistant.send(chats, context, chat, message)
  wait(chats, context, chat)
}

pub fn reply_to_each_message_test() {
  let #(chats, _terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok([chat]) == assistant.list(context, box)
  // A chat starts without a message.
  assert Error("nothing was sent") == wait(chats, context, chat)
  assert Ok("hello there #1") == reply(chats, context, chat, "hello there")
  assert Ok("again #2") == reply(chats, context, chat, "again")
  let assert Ok([
    chat.UserMessage("hello there", []),
    chat.AssistantMessage(text: "hello there #1", tool_calls: [], ..),
    chat.UserMessage("again", []),
    chat.AssistantMessage(text: "again #2", tool_calls: [], ..),
  ]) = assistant.messages(chats, context, chat, 0)
  // Messages are read from an offset.
  let assert Ok([chat.AssistantMessage(text: "again #2", ..)]) =
    assistant.messages(chats, context, chat, 3)
  assert Ok(assistant.Status(
      replying: False,
      streaming: None,
      failure: None,
      steering: [],
      follow_ups: [],
      notice: None,
    ))
    == assistant.status(chats, context, chat)
  let assert Error(terminal.BoxError(box.Invalid(_))) =
    assistant.send(chats, context, chat, "")
}

// A message sent while the chat is running code is given to the llm with the result of the code.
pub fn steer_a_chat_while_it_replies_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, context, chat, "run:perform Sleep(300)")
  let _ = wait_until_running(terminals, context, 100)
  let assert Ok(Nil) = assistant.send(chats, context, chat, "steered")
  let assert Ok(assistant.Status(steering: ["steered"], ..)) =
    assistant.status(chats, context, chat)
  assert Ok("steered #2") == wait(chats, context, chat)
  let assert Ok([
    chat.UserMessage(..),
    chat.AssistantMessage(..),
    chat.ToolResultMessage(..),
    chat.UserMessage("steered", []),
    chat.AssistantMessage(..),
  ]) = assistant.messages(chats, context, chat, 0)
}

// A follow up is sent once the chat has replied.
pub fn follow_up_a_reply_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, context, chat, "run:perform Sleep(300)")
  wait_until_running(terminals, context, 100)
  let assert Ok(Nil) = assistant.follow_up(chats, context, chat, "after")
  let assert Ok(assistant.Status(steering: [], follow_ups: ["after"], ..)) =
    assistant.status(chats, context, chat)
  assert Ok("after #2") == wait(chats, context, chat)
  let assert Ok([
    chat.UserMessage(..),
    chat.AssistantMessage(tool_calls: [_], ..),
    chat.ToolResultMessage(..),
    chat.AssistantMessage(tool_calls: [], ..),
    chat.UserMessage("after", []),
    chat.AssistantMessage(..),
  ]) = assistant.messages(chats, context, chat, 0)
  // A follow up to a chat that is not replying is sent at once.
  assert Ok("again #3")
    == {
      let assert Ok(Nil) = assistant.follow_up(chats, context, chat, "again")
      wait(chats, context, chat)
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
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) = assistant.send(chats, context, chat, "hold:so far")
  let assert assistant.Status(replying: True, failure: None, ..) =
    streamed(chats, context, chat, "so far", 100)
}

// The status once the text has been streamed.
fn streamed(chats, context, chat, text, attempts) {
  let assert Ok(status) = assistant.status(chats, context, chat)
  case status.streaming == Some(text) {
    True -> status
    False if attempts > 0 -> {
      process.sleep(20)
      streamed(chats, context, chat, text, attempts - 1)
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
  ]) = assistant.messages(chats, context, chat, 0)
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
    assistant.status(chats, context, chat)
  // A busy provider is asked once more.
  let assert Ok(chat) = start("test")
  assert Error("Provider returned HTTP 503.")
    == reply(chats, context, chat, "busy:")
}

pub fn chats_are_with_a_provider_in_a_box_test() {
  let #(chats, _terminals, context, box, start) = setup()
  let start_with = fn(box, policy) {
    assistant.start(box, "test", "test", policy, context)
  }
  let assert Error(terminal.BoxError(box.Invalid(_))) = start("other")
  let assert Error(terminal.BoxError(box.Missing)) =
    start_with("missing", "open")
  // The policy is loaded when the chat starts.
  let assert Error(terminal.BoxError(box.Invalid(_))) = start_with(box, "other")
  assert Error(terminal.WorkerMissing)
    == assistant.send(chats, context, "missing", "hello")
  assert Ok([]) == assistant.list(context, box)
  // Another organisation does not see the chat.
  let assert Ok(chat) = start("test")
  let other = storage.Context(..context, organisation: "other")
  assert Error(terminal.WorkerMissing) == assistant.status(chats, other, chat)
}

pub fn stop_a_chat_running_a_tool_call_test() {
  let #(chats, terminals, context, _box, start) = setup()
  let organisation = context.organisation
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) =
    assistant.send(chats, context, chat, "run:perform Sleep(5000)")
  let terminal = wait_until_running(terminals, context, 100)
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: None,
    notice: Some("stopped"),
    ..,
  )) = assistant.stop(chats, context, chat)
  // The code was halted.
  assert Ok(Some(ephemeral.Turn("perform Sleep(5000)", Some(Error("halted")))))
    == ephemeral.wait(terminals, organisation, terminal, 1000)
  // The llm is told the outcome of the call is unknown, and the chat replies to the next message.
  let assert Ok([
    _,
    _,
    chat.ToolResultMessage(text: "Interrupted; outcome unknown", ..),
  ]) = assistant.messages(chats, context, chat, 0)
  assert Ok("again #2") == reply(chats, context, chat, "again")
  let assert Ok(assistant.Status(notice: None, ..)) =
    assistant.status(chats, context, chat)
}

pub fn stop_after_the_same_error_three_times_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  let fail = "!int_add(1, \"a\")"
  let message = "run:" <> string.join([fail, fail, fail, "1"], "\n---\n")
  let _ = reply(chats, context, chat, message)
  let assert Ok(assistant.Status(
    replying: False,
    notice: Some("Same error three times"),
    ..,
  )) = assistant.status(chats, context, chat)
  // The calls that returned are kept.
  let assert Ok(messages) = assistant.messages(chats, context, chat, 0)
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
  let assert Ok(chat) = start("test")
  let assert Ok(Nil) = assistant.send(chats, context, chat, "hold:so far")
  streamed(chats, context, chat, "so far", 100)
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: None,
    notice: Some("stopped"),
    ..,
  )) = assistant.stop(chats, context, chat)
  // What was streamed is not added.
  let assert Ok([chat.UserMessage(..)]) =
    assistant.messages(chats, context, chat, 0)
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
    assistant.retry(chats, context, chat)
  assert Ok("hello #1") == wait(chats, context, chat)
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

pub fn chats_are_kept_after_a_restart_test() {
  let #(chats, _terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  assert Ok("hello #1") == reply(chats, context, chat, "hello")
  let assert Ok(before) = assistant.messages(chats, context, chat, 0)

  let chats = restarted()
  assert Ok(before) == assistant.messages(chats, context, chat, 0)
  assert Ok([chat]) == assistant.list(context, box)
  assert Ok("again #2") == reply(chats, context, chat, "again")
  // What was given to the chat is recorded in order.
  let assert Ok([
    #(_, events.Started(provider: "test", model: "test", policy: "open", ..)),
    #(_, events.Prompted("hello")),
    #(_, events.Thought(0, Ok(_))),
    #(_, events.Prompted("again")),
    #(_, events.Thought(1, Ok(_))),
  ]) = storage.chat_history(context, chat)
}

// The chat runs code with the policy it was started with, as it is when the code runs.
pub fn the_policy_is_kept_after_a_restart_test() {
  let #(chats, _terminals, context, box_id, start) = setup()
  let assert Ok(chat) = start("test")
  helpers.write_file(context, box_id, "/_box/policies/open", fixed_time)
  assert Ok("0") == reply(chats, context, chat, "run:perform Now({})")
  assert Ok("0") == reply(restarted(), context, chat, "run:perform Now({})")
}

// A reply that failed, was retried or was stopped is as it was.
pub fn failures_are_kept_after_a_restart_test() {
  let #(chats, _terminals, context, _box, start) = setup()
  let assert Ok(origin) = origin.from_string("http://localhost:1")
  let missing = provider.Ollama(ollama.Config(origin:, api_key: None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("flaky", missing))
  let assert Ok(chat) = start("flaky")
  let assert Error(reason) = reply(chats, context, chat, "hello")
  let chats = restarted()
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: Some(failure),
    ..,
  )) = assistant.status(chats, context, chat)
  assert failure == reason
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("flaky", llm.start()))
  let assert Ok(_) = assistant.retry(chats, context, chat)
  assert Ok("hello #1") == wait(chats, context, chat)
  let assert Ok(Nil) = assistant.send(chats, context, chat, "hold:waiting")
  let assert Ok(_) = assistant.stop(chats, context, chat)
  let assert Ok(after) = assistant.messages(chats, context, chat, 0)
  let chats = restarted()
  assert Ok(after) == assistant.messages(chats, context, chat, 0)
  // Why the reply stopped is kept until the next message.
  let assert Ok(assistant.Status(
    replying: False,
    streaming: None,
    failure: None,
    notice: Some("stopped"),
    ..,
  )) = assistant.status(chats, context, chat)
  assert Ok("again #3") == reply(chats, context, chat, "again")
  let assert Ok(assistant.Status(notice: None, ..)) =
    assistant.status(restarted(), context, chat)
}

// A follow up waiting for the chat to stop is sent after a restart.
pub fn follow_ups_are_kept_after_a_restart_test() {
  let #(_chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  // The service stopped while the llm replied to the message.
  record(context, chat, [events.Prompted("hello"), events.FollowedUp("later")])
  let chats = restarted()
  assert Ok("later #2") == wait(chats, context, chat)
  let assert Ok([
    chat.UserMessage("hello", []),
    chat.AssistantMessage(text: "hello #1", ..),
    chat.UserMessage("later", []),
    chat.AssistantMessage(..),
  ]) = assistant.messages(chats, context, chat, 0)
}

pub fn continue_a_reply_after_a_restart_test() {
  let #(_chats, _terminals, context, _box, start) = setup()
  let assert Ok(chat) = start("test")
  // The message was recorded but the service stopped before the llm replied.
  record(context, chat, [events.Prompted("hello")])
  assert Ok("hello #1") == wait(restarted(), context, chat)
}

pub fn tool_calls_are_not_run_again_after_a_restart_test() {
  let #(_chats, _terminals, context, box, start) = setup()
  let assert Ok(chat) = start("test")
  // The service stopped while the call ran.
  let completion = chat.Completion("", "", [agent.run_code("first", write_a)])
  record(context, chat, [
    events.Prompted("run:" <> write_a),
    events.Thought(0, Ok(completion)),
  ])
  // The llm is told the call did not return, and answers with that result.
  assert Ok("the service stopped before the call returned")
    == wait(restarted(), context, chat)
  let assert Ok(Error(_)) = file(context, box, "/a.txt")
}

fn record(context, chat, recorded) {
  let assert Ok(history) = storage.chat_history(context, chat)
  let assert Ok(#(previous, _)) = list.last(history)
  list.fold(recorded, previous, fn(previous, event) {
    let assert Ok(row) =
      storage.append_chat_event(context, event, chat, Some(previous))
    row.seq
  })
  Nil
}
