//// A chat is a conversation with an llm about a box. Everything that happens is recorded in its journal.
//// The code of the llm's tool calls runs in terminals, and tool calls from an agent outside the service run the same way.

import cloud/apex/api
import cloud/assistance
import cloud/assistance/calls
import cloud/assistance/context.{type Context}
import cloud/assistance/event
import cloud/assistance/trace
import cloud/storage/data.{type Chat}
import gleam/dict
import gleam/dynamic/decode
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import howdy/content
import howdy/controller
import oas/generator/utils
import overlay/llm/chat as llm
import overlay/llm/tool

/// A chat with the configured llm called `{"llm": name}`.
pub fn create(ctx: controller.Context, box, context: Context) {
  use body <- api.read_json(ctx)
  case decode.run(body, decode.at(["llm"], decode.string)) {
    Error(_) -> api.reason(400, "Expected an llm")
    Ok(llm) -> {
      use chat <- api.try(assistance.start_chat(context, box, llm))
      api.json(encode(chat), 201)
    }
  }
}

pub fn list(box, context: Context) {
  use chats <- api.try(assistance.chats(context, box))
  api.json(json.array(chats, encode), 200)
}

/// The most recent chats of the organisation, `?unnamed=true` includes those in unnamed boxes.
pub fn recent(ctx: controller.Context, context: Context) {
  let unnamed =
    request.get_query(ctx.request)
    |> result.unwrap([])
    |> list.key_find("unnamed")
    == Ok("true")
  use listed <- api.try(assistance.recent_chats(context, 50, unnamed))
  json.array(listed, fn(listed: data.ListedChat) {
    json.object([
      #("id", json.string(listed.chat.id)),
      #("box", json.string(listed.chat.box)),
      #("box_name", json.nullable(listed.box, json.string)),
      #("llm", json.string(listed.chat.llm)),
      #("channel", json.bool(listed.channel)),
      #("at", json.int(listed.at)),
    ])
  })
  |> api.json(200)
}

/// The chat and its conversation, with the terminal each tool call ran in.
pub fn get(id, context: Context) {
  use chat <- api.try(assistance.get_chat(context, id))
  use history <- api.try(assistance.history(context, id))
  use made <- api.try(assistance.terminals(context, id))
  let entries = list.map(history, fn(entry) { entry.1 })
  json.object([
    #("id", json.string(chat.id)),
    #("box", json.string(chat.box)),
    #("llm", json.string(chat.llm)),
    #("replying", json.bool(event.replying(entries))),
    #("messages", json.array(event.conversation(entries), encode_message)),
    #(
      "terminals",
      json.array(made, fn(made) {
        let #(terminal, call) = made
        json.object([
          #("id", json.string(terminal.id)),
          #("call", json.nullable(call, json.string)),
        ])
      }),
    ),
  ])
  |> api.json(200)
}

/// Send `{"message": message}` and wait for the reply. A message sent while the chat is replying
/// is added after the tool calls that are running, and both have the reply that answers them.
/// With `"wait": false` the message is added and the response does not wait for the reply.
pub fn send(ctx: controller.Context, id, context: Context) {
  use body <- api.read_json(ctx)
  let decoder = {
    use message <- decode.field("message", decode.string)
    use wait <- decode.optional_field("wait", True, decode.bool)
    decode.success(#(message, wait))
  }
  case decode.run(body, decoder) {
    Error(_) -> api.reason(400, "Expected a message")
    Ok(#(message, True)) -> {
      use replied <- api.try(assistance.send(context, id, message))
      api.json(json.object([outcome(replied)]), 200)
    }
    Ok(#(message, False)) -> {
      use Nil <- api.try(assistance.add(context, id, message))
      api.status(202)
    }
  }
}

pub fn cancel(id, context: Context) {
  use Nil <- api.try(assistance.cancel(context, id))
  api.status(204)
}

/// The thinking and text of the completion the llm is writing, as much as has arrived.
pub fn arriving(id, context: Context) {
  use arriving <- api.try(assistance.arriving(context, id))
  json.object([
    #("thinking", json.string(arriving.thinking)),
    #("text", json.string(arriving.text)),
  ])
  |> api.json(200)
}

/// Every entry of the journal as a line of JSON with the time it was recorded.
pub fn export(id, context: Context) {
  use history <- api.try(assistance.history(context, id))
  history
  |> list.map(fn(entry) {
    let #(at, entry) = entry
    json.to_string(
      json.object([#("at", json.int(at)), #("entry", event.encode(entry))]),
    )
    <> "\n"
  })
  |> string.concat
  |> content.Text
  |> response.set_body(response.new(200), _)
  |> response.set_header("content-type", "application/x-ndjson")
}

/// OpenTelemetry spans for the chat, its turns, completions and tool calls, as OTLP JSON.
pub fn trace(id, context: Context) {
  use history <- api.try(assistance.history(context, id))
  trace.encode(id, trace.spans(id, history))
  |> api.json(200)
}

/// The names of the llms a chat can be with.
pub fn llms(context: Context) {
  assistance.llms(context)
  |> json.array(json.string)
  |> api.json(200)
}

/// Run tool calls from an agent outside the service, `{"tool_calls": calls}` in the shape OpenAI uses.
/// Each call's code runs in a terminal of its own in the box, at the same time, and the response has
/// a tool message for each call with the terminal it ran in.
pub fn calls(ctx: controller.Context, box, context: Context) {
  use body <- api.read_json(ctx)
  let call = {
    use id <- decode.field("id", decode.string)
    use name <- decode.subfield(["function", "name"], decode.string)
    use arguments <- decode.subfield(["function", "arguments"], decode.string)
    case json.parse(arguments, utils.fields_decoder()) {
      Ok(arguments) ->
        decode.success(tool.Call(id, tool.FunctionCall(name, arguments)))
      Error(_) ->
        decode.failure(
          tool.Call(id, tool.FunctionCall(name, dict.new())),
          "JSON arguments",
        )
    }
  }
  case decode.run(body, decode.at(["tool_calls"], decode.list(call))) {
    Error(_) -> api.reason(400, "Expected tool calls")
    Ok(tool_calls) -> {
      use returned <- api.try(assistance.run_tool_calls(
        context,
        box,
        tool_calls,
      ))
      json.array(returned, fn(returned: calls.Returned) {
        json.object([
          #("role", json.string("tool")),
          #("tool_call_id", json.string(returned.call)),
          #("terminal", json.nullable(returned.terminal, json.string)),
          #(
            "content",
            json.string(case returned.result {
              Ok(text) | Error(text) -> text
            }),
          ),
          #("error", json.bool(result.is_error(returned.result))),
        ])
      })
      |> api.json(200)
    }
  }
}

fn outcome(replied) {
  case replied {
    Ok(reply) -> #("reply", json.string(reply))
    Error(reason) -> #("error", json.string(reason))
  }
}

pub fn encode(chat: Chat) {
  json.object([
    #("id", json.string(chat.id)),
    #("box", json.string(chat.box)),
    #("llm", json.string(chat.llm)),
  ])
}

fn encode_message(message) {
  case message {
    llm.UserMessage(text, _) ->
      json.object([
        #("role", json.string("user")),
        #("content", json.string(text)),
      ])
    llm.AssistantMessage(_, text, calls) ->
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string(text)),
        #(
          "tool_calls",
          json.array(calls, fn(call: tool.Call) {
            json.object([
              #("id", json.string(call.id)),
              #("name", json.string(call.function.name)),
              #("arguments", utils.fields_to_json(call.function.arguments)),
            ])
          }),
        ),
      ])
    llm.ToolResultMessage(id, text, _) ->
      json.object([
        #("role", json.string("tool")),
        #("tool_call_id", json.string(id)),
        #("content", json.string(text)),
      ])
  }
}
