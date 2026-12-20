//// The controller for chats, a chat is a conversation with an llm about a box.

import cloud/access
import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/assistance/chat
import cloud/compute/box as box_
import cloud/compute/terminal
import gleam/http/request
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import overlay/llm/chat as llm
import overlay/llm/tool

/// Start a chat in the box with a model of one of the organisation's llm providers, messages are sent to it after.
/// The code of the llm's tool calls runs with the box's policy named in the request,
/// a client with a policy can only start a chat with its own.
pub fn start(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  use schema.StartChat(provider:, model:, policy:) <- server.read_json(
    request,
    schema.start_chat_decoder(),
  )
  use Nil <- respond(case access.can_use_policy(permission, box, policy) {
    True -> Ok(Nil)
    False -> Error(terminal.BoxError(box_.Missing))
  })
  let storage = context.storage(context, permission.organisation)
  use id <- respond(chat.start(box, provider, model, policy, storage))
  schema.Chat(id:, box:)
  |> schema.chat_to_json
  |> server.json(201)
}

pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  let storage = context.storage(context, organisation)
  use ids <- respond(chat.list(storage, box))
  schema.Chats(ids)
  |> schema.chats_to_json
  |> server.json(200)
}

pub fn get(request: request.Request(_), id: String, context: context.Context) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use status <- respond(chat.status(
    context.chats,
    context.storage(context, organisation),
    id,
  ))
  status_to_json(status)
}

pub fn messages(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  let offset = {
    use query <- result.try(request.get_query(request))
    case list.key_find(query, "offset") {
      Ok(value) -> int.parse(value)
      Error(_) -> Ok(0)
    }
  }
  case offset {
    Ok(n) if n >= 0 -> {
      use messages <- respond(chat.messages(
        context.chats,
        context.storage(context, organisation),
        id,
        n,
      ))
      list.map(messages, message_to_schema)
      |> schema.messages_to_json
      |> server.json(200)
    }
    _ -> server.reason(400, "Expected a non-negative integer offset")
  }
}

/// The response is `202` as soon as the chat starts replying, read its messages for the reply.
/// A message sent while the chat is replying steers the reply.
pub fn send(request: request.Request(_), id: String, context: context.Context) {
  submit(request, id, context, chat.send)
}

/// A message to send once the chat would otherwise stop, at once if it is not replying.
pub fn follow_up(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  submit(request, id, context, chat.follow_up)
}

fn submit(request, id, context: context.Context, submit) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use body <- server.read_body(request)
  case json.parse_bits(body, schema.send_message_decoder()) {
    Ok(schema.SendMessage(message:)) -> {
      use Nil <- respond(submit(
        context.chats,
        context.storage(context, organisation),
        id,
        message,
      ))
      server.status(202)
    }
    Error(_) -> server.reason(400, "Expected a string message")
  }
}

/// Stop the chat replying, the code of its tool call is halted.
pub fn stop(request: request.Request(_), id: String, context: context.Context) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use status <- respond(chat.stop(
    context.chats,
    context.storage(context, organisation),
    id,
  ))
  status_to_json(status)
}

/// Make the request of a reply that failed again.
pub fn retry(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use status <- respond(chat.retry(
    context.chats,
    context.storage(context, organisation),
    id,
  ))
  status_to_json(status)
}

fn status_to_json(status) {
  let chat.Status(
    replying:,
    streaming:,
    failure:,
    steering:,
    follow_ups:,
    notice:,
  ) = status
  schema.ChatStatus(
    replying:,
    streaming:,
    failure:,
    steering:,
    follow_ups:,
    notice:,
  )
  |> schema.chat_status_to_json
  |> server.json(200)
}

fn respond(result, next) {
  case result {
    Ok(value) -> next(value)
    Error(terminal.WorkerMissing) -> server.reason(404, "Chat not found")
    Error(terminal.BoxError(reason)) ->
      server.box_error(reason, "Box not found")
    Error(terminal.WorkerTimeout) -> server.reason(504, "Chat did not respond")
    Error(_) -> server.reason(500, "Chat unavailable")
  }
}

fn message_to_schema(message) {
  case message {
    llm.UserMessage(text, _) -> schema.UserMessage(content: text)
    llm.AssistantMessage(_, text, calls) ->
      schema.AssistantMessage(
        content: text,
        tool_calls: list.map(calls, fn(call: tool.Call) {
          schema.ToolCall(
            id: call.id,
            name: call.function.name,
            arguments: call.function.arguments,
          )
        }),
      )
    llm.ToolResultMessage(id, text, _) ->
      schema.ToolMessage(tool_call_id: id, content: text)
  }
}
