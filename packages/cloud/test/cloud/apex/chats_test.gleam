import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/apex/context
import cloud/apex/terminals_test
import cloud/helpers
import cloud/llm
import gleam/dict
import gleam/json
import gleam/option.{Some}

fn context() {
  let context = helpers.apex_context()
  context.Context(..context, llms: dict.from_list([#("test", llm.start())]))
}

pub fn chat_about_a_box_test() {
  let context = context()
  let #(token, _) = helpers.member(context.conn)
  assert Ok(schema.Llms(["test"]))
    == client.llms_operation(token)
    |> helpers.dispatch(context)
    |> client.llms_response
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(chat) =
    client.start_chat_operation(token, box.id, "test", "hello")
    |> helpers.dispatch(context)
    |> client.start_chat_response
  assert schema.Chat(chat.id, box.id, "test", False, [
      schema.UserMessage("hello"),
      schema.AssistantMessage("hello #1", []),
    ])
    == chat

  assert Ok(Some(schema.Reply(Ok("again #2"))))
    == client.send_message_operation(token, chat.id, "again")
    |> helpers.dispatch(context)
    |> client.send_message_response
  let assert Ok(schema.Chat(messages: [_, _, _, _], replying: False, ..)) =
    client.get_chat_operation(token, chat.id)
    |> helpers.dispatch(context)
    |> client.get_chat_response
  assert Ok(schema.Chats([chat.id]))
    == client.list_chats_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.list_chats_response
  // Nothing is arriving and cancelling a chat that has replied changes nothing.
  assert Ok(schema.Arriving("", ""))
    == client.arriving_operation(token, chat.id)
    |> helpers.dispatch(context)
    |> client.arriving_response
  let response =
    client.cancel_chat_operation(token, chat.id)
    |> helpers.dispatch(context)
  assert 204 == response.status

  // Each message is a turn and each completion a span in it.
  let response =
    client.chat_trace_operation(token, chat.id)
    |> helpers.dispatch(context)
  assert 200 == response.status
  let assert Ok([[["chat", "turn", "chat", "turn", "chat"]]]) =
    json.parse_bits(response.body, terminals_test.span_names())
}

pub fn chats_are_with_a_configured_llm_test() {
  let context = context()
  let #(token, _) = helpers.member(context.conn)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let response =
    client.start_chat_operation(token, box.id, "other", "hello")
    |> helpers.dispatch(context)
  assert 422 == response.status
  let response =
    client.get_chat_operation(token, "missing")
    |> helpers.dispatch(context)
  assert 404 == response.status
  assert Error("unexpected status: 404")
    == client.send_message_operation(token, "missing", "hi")
    |> helpers.dispatch(context)
    |> client.send_message_response
}
