import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/apex/context as apex
import cloud/helpers
import cloud/llm
import cloud/storage/data/providers
import gleam/erlang/process
import gleam/option.{None}

pub fn chat_about_a_box_test() {
  let context = helpers.apex_context()
  let send = helpers.dispatch(_, context)
  let #(token, organisation) = helpers.member(context.conn)
  assert 204
    == send(client.set_provider_operation(
      token,
      providers.Provider("test", llm.start()),
    )).status
  let assert Ok(box) =
    send(client.create_box_operation(token, "home"))
    |> client.create_box_response
  open_policy(context, organisation, box.id)
  let assert Ok(schema.Chat(id: chat, box: started)) =
    send(client.start_chat_operation(token, box.id, "test", "test", "open"))
    |> client.start_chat_response
  assert box.id == started
  assert Ok(schema.Chats([chat]))
    == send(client.list_chats_operation(token, box.id))
    |> client.list_chats_response

  assert Ok(Nil)
    == send(client.send_message_operation(token, chat, "hello"))
    |> client.send_message_response
  replied(context, token, chat, 100)
  assert Ok([
      schema.UserMessage("hello"),
      schema.AssistantMessage("hello #1", []),
    ])
    == send(client.get_messages_operation(token, chat, 0))
    |> client.get_messages_response
  assert Ok(Nil)
    == send(client.send_message_operation(token, chat, "again"))
    |> client.send_message_response
  replied(context, token, chat, 100)
  assert Ok([
      schema.UserMessage("again"),
      schema.AssistantMessage("again #2", []),
    ])
    == send(client.get_messages_operation(token, chat, 2))
    |> client.get_messages_response
  // A follow up to a chat that is not replying is sent at once.
  assert Ok(Nil)
    == send(client.follow_up_operation(token, chat, "later"))
    |> client.follow_up_response
  replied(context, token, chat, 100)
  assert Ok([
      schema.UserMessage("later"),
      schema.AssistantMessage("later #3", []),
    ])
    == send(client.get_messages_operation(token, chat, 4))
    |> client.get_messages_response
  // Stopping or retrying a chat that has replied changes nothing.
  let idle =
    schema.ChatStatus(
      replying: False,
      streaming: None,
      failure: None,
      steering: [],
      follow_ups: [],
      notice: None,
    )
  assert Ok(idle)
    == send(client.stop_chat_operation(token, chat))
    |> client.stop_chat_response
  assert Ok(idle)
    == send(client.retry_chat_operation(token, chat))
    |> client.retry_chat_response
}

pub fn chats_are_with_a_provider_in_an_organisation_test() {
  let context = helpers.apex_context()
  let send = helpers.dispatch(_, context)
  let #(token, organisation) = helpers.member(context.conn)
  let assert Ok(box) =
    send(client.create_box_operation(token, "home"))
    |> client.create_box_response
  open_policy(context, organisation, box.id)
  assert 422
    == send(client.start_chat_operation(token, box.id, "other", "test", "open")).status
  assert 204
    == send(client.set_provider_operation(
      token,
      providers.Provider("test", llm.start()),
    )).status
  let assert Ok(schema.Chat(id: chat, ..)) =
    send(client.start_chat_operation(token, box.id, "test", "test", "open"))
    |> client.start_chat_response
  // The policy must load.
  assert 422
    == send(client.start_chat_operation(token, box.id, "test", "test", "other")).status
  let #(other, _) = helpers.member(context.conn)
  assert 404 == send(client.get_chat_operation(other, chat)).status
  assert 404 == send(client.get_messages_operation(other, chat, 0)).status
  assert 404 == send(client.send_message_operation(other, chat, "hi")).status
  assert 404 == send(client.follow_up_operation(other, chat, "hi")).status
  assert 404 == send(client.stop_chat_operation(other, chat)).status
  assert 404 == send(client.retry_chat_operation(other, chat)).status
  assert 400 == send(client.get_messages_operation(token, chat, -1)).status
}

fn open_policy(context, organisation, box) {
  let storage = apex.storage(context, organisation)
  helpers.write_file(storage, box, "/_box/policies/open", helpers.open_policy)
}

fn replied(context, token, chat, attempts) {
  let assert Ok(schema.ChatStatus(replying:, failure:, ..)) =
    client.get_chat_operation(token, chat)
    |> helpers.dispatch(context)
    |> client.get_chat_response
  case replying {
    False -> {
      assert None == failure
    }
    True if attempts > 0 -> {
      process.sleep(20)
      replied(context, token, chat, attempts - 1)
    }
    True -> panic as "the chat did not reply"
  }
}
