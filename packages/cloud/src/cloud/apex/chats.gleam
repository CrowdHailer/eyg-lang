//// The controller for chats, a chat is a conversation with an llm about a box.

import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/assistance
import cloud/assistance/conversation
import cloud/assistance/trace
import gleam/http/request
import gleam/list
import overlay/llm/chat as llm
import overlay/llm/tool

/// The names of the llms a chat can be with.
pub fn llms(request: request.Request(_), context: context.Context) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  schema.Llms(names: assistance.llms(chats))
  |> schema.llms_to_json
  |> server.json(200)
}

/// Start a chat in the box with the llm by sending it a message, the response is after the llm replies.
pub fn start(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use schema.StartChat(llm:, message:) <- server.read_json(
    request,
    schema.start_chat_decoder(),
  )
  use #(id, _reply) <- server.try(assistance.start_chat(
    chats,
    box,
    llm,
    message,
  ))
  use chat <- server.try(assistance.get_chat(chats, id))
  server.json(schema.chat_to_json(to_schema(id, chat)), 201)
}

pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use ids <- server.try(assistance.chats(chats, box))
  server.json(schema.chats_to_json(schema.Chats(ids:)), 200)
}

/// The chat and its conversation.
pub fn get(request: request.Request(_), id: String, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use chat <- server.try(assistance.get_chat(chats, id))
  server.json(schema.chat_to_json(to_schema(id, chat)), 200)
}

/// Send the message and respond with the reply.
/// A message sent while the chat is replying is part of that reply, the response is `202`.
pub fn send(request: request.Request(_), id: String, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use schema.SendMessage(message:) <- server.read_json(
    request,
    schema.send_message_decoder(),
  )
  use sent <- server.try(assistance.send(chats, id, message))
  case sent {
    assistance.Replied(reply) ->
      server.json(schema.reply_to_json(schema.Reply(reply:)), 200)
    assistance.Added -> server.status(202)
  }
}

pub fn cancel(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use Nil <- server.try(assistance.cancel(chats, id))
  server.status(204)
}

/// The thinking and text of the completion the llm is writing, as much as has arrived.
pub fn arriving(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  // Only the organisation's chats are shown.
  use _ <- server.try(assistance.get_chat(chats, id))
  let arriving = assistance.arriving(chats, id)
  schema.Arriving(thinking: arriving.thinking, text: arriving.text)
  |> schema.arriving_to_json
  |> server.json(200)
}

/// OpenTelemetry spans for the chat, its turns, completions and tool calls, as OTLP JSON.
pub fn trace(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let chats = context.assistance(context, organisation)
  use timeline <- server.try(assistance.timeline(chats, id))
  trace.encode(id, trace.spans(id, timeline))
  |> server.json(200)
}

fn to_schema(id, chat: assistance.Chat) {
  let assistance.Chat(box:, llm:, events:) = chat
  schema.Chat(
    id:,
    box:,
    llm:,
    replying: conversation.replying(events),
    messages: list.map(conversation.history(events), message_to_schema),
  )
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
