import cloud/assistance
import cloud/assistance/conversation
import cloud/assistance/live
import cloud/compute
import cloud/compute/box
import cloud/file_system
import cloud/helpers
import cloud/llm
import cloud/storage
import cloud/storage/data/chats
import cloud/web
import gleam/dict
import gleam/erlang/process
import gleam/option.{Some}
import gleam/string
import multiformats/cid/v1
import overlay/llm/chat

const write_a =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const write_b =
  "perform WriteFile({path: \"/b.txt\", contents: !string_to_binary(\"b\")})"

const read_a = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

fn context() {
  let assert Ok(live) = live.start()
  let llms = dict.from_list([#("test", llm.start())])
  let terminals = helpers.terminals()
  assistance.Context(
    storage: helpers.context(),
    hub: helpers.hub(),
    terminals:,
    llms:,
    live:,
  )
}

fn box(context: assistance.Context) {
  let assert Ok(box) = compute.create_named_box(context.storage, "home")
  box
}

fn events(context, chat) {
  let assert Ok(assistance.Chat(events:, ..)) =
    assistance.get_chat(context, chat)
  events
}

fn file(context: assistance.Context, box, path) {
  case storage.get_box_revisions(context.storage, box) {
    Ok([revision, ..]) -> {
      let assert Ok(#(root, <<>>)) = v1.from_string(revision.root)
      case storage.run(context.storage, file_system.read(root, path)) {
        Ok(Ok(bytes)) -> Ok(bytes)
        _ -> Error(Nil)
      }
    }
    _ -> Error(Nil)
  }
}

pub fn reply_after_running_tool_calls_test() {
  let context = context()
  let box = box(context)
  let message = "run:" <> write_a <> "\n---\n" <> read_a
  let assert Ok(#(chat, Ok(reply))) =
    assistance.start_chat(context, box, "test", message)
  assert string.starts_with(reply, "Ok(")
  let assert [
    chats.Started(message: sent, ..),
    chats.Replied(completion: chat.Completion(tool_calls: [first], ..)),
    chats.Returned(call: first_id, result: Ok(_)),
    chats.Replied(completion: chat.Completion(tool_calls: [second], ..)),
    chats.Returned(call: second_id, result: Ok(result)),
    chats.Replied(completion: chat.Completion(
      content: finished,
      tool_calls: [],
      ..,
    )),
  ] = events(context, chat)
  assert sent == message
  assert first.id == first_id && second.id == second_id
  assert first_id != second_id
  assert reply == result && reply == finished
  // Each call ran as the only code of a terminal of its own.
  let assert Ok(compute.Transcript(
    turns: [compute.Turn(outcome: Some(Ok(_)), ..)],
    ..,
  )) =
    compute.terminal_transcript(
      context.storage,
      assistance.terminal_id(chat, first_id),
    )
  assert Ok(<<"a">>) == file(context, box, "/a.txt")
  assert Ok([chat]) == assistance.chats(context, box)
}

pub fn tool_calls_run_at_the_same_time_test() {
  let context = context()
  let box = box(context)
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let message =
    "all:let _ = "
    <> web.get(port, "/hold")
    <> "\n"
    <> write_a
    <> "\n---\n"
    <> write_b
  let done = process.new_subject()
  process.spawn(fn() {
    process.send(done, assistance.start_chat(context, box, "test", message))
  })
  // The second call finishes while the first waits for its response.
  let assert Ok(release) = process.receive(arrived, 5000)
  wait_until(fn() { file(context, box, "/b.txt") == Ok(<<"b">>) }, 100)
  process.send(release, Nil)
  let assert Ok(Ok(#(chat, Ok(reply)))) = process.receive(done, 5000)
  let assert [_, _] = string.split(reply, "\n")
  let assert [
    chats.Started(..),
    chats.Replied(completion: chat.Completion(tool_calls: [_, _], ..)),
    chats.Returned(result: Ok(_), ..),
    chats.Returned(result: Ok(_), ..),
    chats.Replied(completion: chat.Completion(tool_calls: [], ..)),
  ] = events(context, chat)
  assert Ok(<<"a">>) == file(context, box, "/a.txt")
}

pub fn messages_sent_while_tool_calls_run_test() {
  let context = context()
  let box = box(context)
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let done = process.new_subject()
  let message = "run:" <> web.get(port, "/hold")
  process.spawn(fn() {
    process.send(done, assistance.start_chat(context, box, "test", message))
  })
  let assert Ok(release) = process.receive(arrived, 5000)
  let assert Ok([chat]) = assistance.chats(context, box)
  // Added while the call runs, it is sent to the llm after the call's result.
  assert Ok(assistance.Added) == assistance.send(context, chat, "also")
  process.send(release, Nil)
  let assert Ok(Ok(#(_, Ok("also #2")))) = process.receive(done, 5000)
  let events = events(context, chat)
  assert !conversation.replying(events)
  let assert [
    chat.UserMessage(_, []),
    chat.AssistantMessage(..),
    chat.ToolResultMessage(..),
    chat.UserMessage("also", []),
    chat.AssistantMessage(..),
  ] = conversation.history(events)
}

pub fn messages_sent_after_a_reply_are_replied_to_test() {
  let context = context()
  let box = box(context)
  let assert Ok(#(chat, Ok("hello #1"))) =
    assistance.start_chat(context, box, "test", "hello")
  assert Ok(assistance.Replied(Ok("again #2")))
    == assistance.send(context, chat, "again")
}

pub fn cancel_a_chat_waiting_for_a_tool_call_test() {
  let context = context()
  let box = box(context)
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let done = process.new_subject()
  let message = "run:" <> web.get(port, "/hold")
  process.spawn(fn() {
    process.send(done, assistance.start_chat(context, box, "test", message))
  })
  let assert Ok(release) = process.receive(arrived, 5000)
  let assert Ok([chat]) = assistance.chats(context, box)
  assert Ok(Nil) == assistance.cancel(context, chat)
  process.send(release, Nil)
  let assert Ok(Ok(#(_, Error("cancelled")))) = process.receive(done, 5000)
  let assert [
    chats.Started(..),
    chats.Replied(completion: chat.Completion(tool_calls: [call], ..)),
    chats.Returned(call: returned, result: Error("cancelled")),
    chats.Cancelled,
  ] = events(context, chat)
  assert call.id == returned
  // The call's terminal was halted.
  let assert Ok(compute.Transcript(
    turns: [compute.Turn(outcome: Some(Error("halted")), ..)],
    ..,
  )) =
    compute.terminal_transcript(
      context.storage,
      assistance.terminal_id(chat, call.id),
    )
  // The llm is told the reply was cancelled.
  assert Ok(assistance.Replied(Ok("again #3")))
    == assistance.send(context, chat, "again")
}

pub fn show_a_completion_as_it_arrives_test() {
  let context = context()
  let box = box(context)
  let done = process.new_subject()
  process.spawn(fn() {
    let started =
      assistance.start_chat(context, box, "test", "slow: a longer message")
    process.send(done, started)
  })
  wait_until(fn() { assistance.chats(context, box) != Ok([]) }, 100)
  let assert Ok([chat]) = assistance.chats(context, box)
  wait_until(fn() { assistance.arriving(context, chat).text != "" }, 100)
  let assert Ok(Ok(#(_, Ok(reply)))) = process.receive(done, 5000)
  assert reply == "slow: a longer message #1"
  assert live.nothing == assistance.arriving(context, chat)
}

pub fn chats_are_with_a_configured_llm_in_a_box_test() {
  let context = context()
  let box = box(context)
  let assert Error(box.Invalid(_)) =
    assistance.start_chat(context, box, "other", "hello")
  assert Error(box.Missing)
    == assistance.start_chat(context, "missing", "test", "hello")
  assert Error(box.Missing) == assistance.send(context, "missing", "hello")
  assert Ok([]) == assistance.chats(context, box)
}

fn wait_until(check, attempts) {
  case check() {
    True -> Nil
    False if attempts > 0 -> {
      process.sleep(20)
      wait_until(check, attempts - 1)
    }
    False -> panic as "condition was not met"
  }
}
