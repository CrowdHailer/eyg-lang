import cloud/assistance
import cloud/assistance/chat
import cloud/assistance/event
import cloud/chat_helpers
import cloud/compute
import cloud/compute/box
import cloud/helpers
import cloud/server
import cloud/terminal_helpers
import gleam/erlang/process
import gleam/http
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import oas/generator/utils
import overlay/llm/chat as llm
import overlay/llm/tool
import pog

const write =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

pub fn reply_after_running_tool_calls_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(context, talk) = chat_helpers.chat(context, server)
  let message = "run:" <> write <> "\n---\n" <> read
  let assert Ok(Ok(reply)) = chat_helpers.send(context, talk, message)
  assert string.starts_with(reply, "Ok(")
  let assert [
    event.Sent(sent),
    event.Replied(llm.Completion(tool_calls: [first], ..)),
    event.Returned(first_id, Ok(_)),
    event.Replied(llm.Completion(tool_calls: [second], ..)),
    event.Returned(second_id, Ok(result)),
    event.Replied(llm.Completion(content: finished, tool_calls: [], ..)),
  ] = chat_helpers.entries(context, talk)
  assert sent == message
  assert first.id == first_id && second.id == second_id
  assert first_id != second_id
  assert reply == result && reply == finished
  assert 3 == server.count_requests(server, http.Post, "/api/chat")
  // Each call ran as the only turn of a terminal of its own.
  let assert Ok(terminals) = assistance.terminals(context, talk.id)
  assert [first_id, second_id]
    == list.filter_map(terminals, fn(ran) { option.to_result(ran.1, Nil) })
    |> list.sort(string.compare)
  list.each(terminals, fn(ran) {
    let assert [_, _] = terminal_helpers.entries(context.compute, ran.0)
  })
  assert Ok(<<"a">>) == chat_helpers.file(context, talk, "/a.txt")
}

pub fn tool_calls_run_at_the_same_time_test() {
  let context = helpers.member()
  let arrived = process.new_subject()
  let server = server.start(arrived)
  let #(context, talk) = chat_helpers.chat(context, server)
  let slow = server.fetch(server, "GET", "/slow")
  let write_b =
    "perform WriteFile({path: \"/b.txt\", contents: !string_to_binary(\"b\")})"
  let message = "all:let _ = " <> slow <> "\n" <> write <> "\n---\n" <> write_b
  let done = process.new_subject()
  process.spawn(fn() {
    process.send(done, chat_helpers.send(context, talk, message))
  })
  // The second call finishes while the first waits for its response.
  let assert Ok(release) = process.receive(arrived, 5000)
  helpers.wait_until(
    fn() { chat_helpers.file(context, talk, "/b.txt") == Ok(<<"b">>) },
    500,
  )
  process.send(release, Nil)
  let assert Ok(Ok(Ok(reply))) = process.receive(done, 5000)
  let assert [_, _] = string.split(reply, "\n")
  let assert [
    event.Sent(_),
    event.Replied(llm.Completion(tool_calls: [_, _], ..)),
    event.Returned(_, Ok(_)),
    event.Returned(_, Ok(_)),
    event.Replied(llm.Completion(tool_calls: [], ..)),
  ] = chat_helpers.entries(context, talk)
  assert Ok(<<"a">>) == chat_helpers.file(context, talk, "/a.txt")
}

pub fn messages_sent_while_tool_calls_run_test() {
  let context = helpers.member()
  let arrived = process.new_subject()
  let server = server.start(arrived)
  let #(context, talk) = chat_helpers.chat(context, server)
  let done = process.new_subject()
  let slow = server.fetch(server, "GET", "/slow")
  process.spawn(fn() {
    process.send(done, chat_helpers.send(context, talk, "run:" <> slow))
  })
  let assert Ok(release) = process.receive(arrived, 5000)
  // Added while the call runs, it is sent to the llm after the call's result.
  let assert Ok(Nil) = chat_helpers.add(context, talk, "also")
  assert event.replying(chat_helpers.entries(context, talk))
  process.send(release, Nil)
  let assert Ok(Ok(Ok("also #2"))) = process.receive(done, 5000)
  assert !event.replying(chat_helpers.entries(context, talk))
  let assert [
    llm.UserMessage(_, []),
    llm.AssistantMessage(..),
    llm.ToolResultMessage(..),
    llm.UserMessage("also", []),
    llm.AssistantMessage(..),
  ] = event.conversation(chat_helpers.entries(context, talk))
}

pub fn messages_sent_after_a_reply_are_replied_to_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(context, talk) = chat_helpers.chat(context, server)
  let assert Ok(Ok("hello #1")) = chat_helpers.send(context, talk, "hello")
  let assert Ok(Nil) = chat_helpers.add(context, talk, "later")
  let assert event.Ask(_) = event.next(chat_helpers.entries(context, talk))
  let assert Ok(Ok("later #2")) = chat.reply(context, talk)
  // There is nothing more to reply to, the last reply is given again.
  let assert Ok(Ok("later #2")) = chat.reply(context, talk)
  assert 2 == server.count_requests(server, http.Post, "/api/chat")
}

pub fn a_rejected_change_is_the_calls_result_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(context, talk) = chat_helpers.chat(context, server)
  let invalid =
    "perform WriteFile({path: \"/bad.eyg\", contents: !string_to_binary(\"let x =\")})"
  let assert Ok(Ok(reply)) = chat_helpers.send(context, talk, "run:" <> invalid)
  assert string.contains(reply, "File changes rejected")
  assert Error(Nil) == chat_helpers.file(context, talk, "/bad.eyg")
}

pub fn chats_need_a_configured_llm_test() {
  let context = helpers.member()
  let home = helpers.box(context.compute.storage, "home")
  let assert Error(box.Invalid(["No llm is configured as missing"])) =
    assistance.start_chat(context, home.pointer.id, "missing")
}

pub fn recent_chats_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(context, first) = chat_helpers.chat(context, server)
  let assert Ok(second) = assistance.start_chat(context, first.box, "test")
  let assert Ok([newest]) = assistance.recent_chats(context, 1, False)
  assert newest.chat == second
  // Chats in unnamed boxes are only listed when asked for.
  let assert Ok(unnamed) = compute.start_terminal(context.compute.storage)
  let assert Ok(third) = assistance.start_chat(context, unnamed.box, "test")
  let assert Ok([_, _]) = assistance.recent_chats(context, 10, False)
  let assert Ok([listed, _, _]) = assistance.recent_chats(context, 10, True)
  assert listed.chat == third && listed.box == None
}

pub fn run_tool_calls_from_outside_the_service_test() {
  let context = helpers.member()
  let home = helpers.box(context.compute.storage, helpers.unique("agent"))
  let call = fn(id, code) {
    let assert Ok(arguments) =
      json.object([#("code", json.string(code))])
      |> json.to_string
      |> json.parse(utils.fields_decoder())
    tool.Call(id, tool.FunctionCall("run", arguments))
  }
  let assert Ok([a, b]) =
    assistance.run_tool_calls(context, home.pointer.id, [
      call("a", "!int_add(1, 2)"),
      call("b", "!int_add(1, \"two\")"),
    ])
  assert #("a", "b") == #(a.call, b.call)
  let assert Ok(three) = a.result
  assert string.contains(three, "3")
  let assert Error(_) = b.result
  // Each call ran in a terminal of its own in the box.
  let assert Some(terminal) = a.terminal
  let assert Ok(ran) = compute.get_terminal(context.compute.storage, terminal)
  assert ran.box == home.pointer.id
  assert a.terminal != b.terminal
  assert Error(box.Missing) == assistance.run_tool_calls(context, "gone", [])
}

pub fn a_failed_reply_is_told_to_the_llm_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(with_llm, talk) = chat_helpers.chat(context, server)
  // The llm is not configured any more.
  let assert Ok(Error("the llm test is not configured")) =
    chat_helpers.send(context, talk, "hello")
  let assert Ok(Ok("again #3")) = chat_helpers.send(with_llm, talk, "again")
  let assert [
    llm.UserMessage("hello", []),
    llm.UserMessage(failed, []),
    llm.UserMessage("again", []),
    llm.AssistantMessage(..),
  ] = event.conversation(chat_helpers.entries(context, talk))
  assert failed == "The last reply failed.\nthe llm test is not configured"
}

pub fn continue_after_stopping_at_any_entry_test() {
  let context = helpers.member()
  let server = server.start(process.new_subject())
  let #(context, talk) = chat_helpers.chat(context, server)
  let code = fn(path) {
    "let _ = " <> server.fetch(server, "GET", path) <> "\n" <> write
  }
  let message = "run:" <> code("/one") <> "\n---\n" <> code("/two")
  let assert Ok(Ok(reply)) = chat_helpers.send(context, talk, message)
  let entries = chat_helpers.entries(context, talk)
  down_from(list.length(entries) - 1)
  |> list.each(fn(kept) {
    // As if the chat stopped after its first `kept` entries.
    let assert Ok(_) =
      "DELETE FROM organisation_events
      WHERE organisation = $1 AND entity_type = 'chat' AND entity_id = $2 AND seq NOT IN (
        SELECT seq FROM organisation_events
        WHERE organisation = $1 AND entity_type = 'chat' AND entity_id = $2
        ORDER BY seq LIMIT $3 + 1
      )"
      |> pog.query()
      |> pog.parameter(pog.text(talk.organisation))
      |> pog.parameter(pog.text(talk.id))
      |> pog.parameter(pog.int(kept))
      |> pog.execute(helpers.conn())
    let assert Ok(Ok(again)) = chat.reply(context, talk)
    assert again == reply
    assert entries == chat_helpers.entries(context, talk)
  })
  // The code of each call ran once.
  assert 1 == server.count_requests(server, http.Get, "/one")
  assert 1 == server.count_requests(server, http.Get, "/two")
}

// The numbers from n down to 1.
fn down_from(n) {
  case n < 1 {
    True -> []
    False -> [n, ..down_from(n - 1)]
  }
}
