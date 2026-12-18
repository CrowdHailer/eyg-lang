//// JSON for chat messages, so a host can store a chat's history and
//// restore it later. Only completed history is stored, a run in progress
//// ends when its host restarts.

import gleam/dynamic/decode
import gleam/json
import oas/generator/utils
import overlay/llm/chat
import overlay/llm/tool

pub fn encode(message: chat.Message(tool.Call)) -> json.Json {
  case message {
    chat.UserMessage(text:, images:) ->
      json.object([
        #("role", json.string("user")),
        #("text", json.string(text)),
        #("images", json.array(images, json.string)),
      ])
    chat.AssistantMessage(thinking:, text:, tool_calls:) ->
      json.object([
        #("role", json.string("assistant")),
        #("thinking", json.string(thinking)),
        #("text", json.string(text)),
        #("tool_calls", json.array(tool_calls, encode_call)),
      ])
    chat.ToolResultMessage(tool_call_id:, text:, images:) ->
      json.object([
        #("role", json.string("tool")),
        #("tool_call_id", json.string(tool_call_id)),
        #("text", json.string(text)),
        #("images", json.array(images, json.string)),
      ])
  }
}

fn encode_call(call: tool.Call) {
  json.object([
    #("id", json.string(call.id)),
    #("name", json.string(call.function.name)),
    #("arguments", utils.fields_to_json(call.function.arguments)),
  ])
}

pub fn decoder() -> decode.Decoder(chat.Message(tool.Call)) {
  use role <- decode.field("role", decode.string)
  case role {
    "user" -> {
      use text <- decode.field("text", decode.string)
      use images <- decode.field("images", decode.list(decode.string))
      decode.success(chat.UserMessage(text:, images:))
    }
    "assistant" -> {
      use thinking <- decode.field("thinking", decode.string)
      use text <- decode.field("text", decode.string)
      use tool_calls <- decode.field("tool_calls", decode.list(call_decoder()))
      decode.success(chat.AssistantMessage(thinking:, text:, tool_calls:))
    }
    "tool" -> {
      use tool_call_id <- decode.field("tool_call_id", decode.string)
      use text <- decode.field("text", decode.string)
      use images <- decode.field("images", decode.list(decode.string))
      decode.success(chat.ToolResultMessage(tool_call_id:, text:, images:))
    }
    _ -> decode.failure(chat.UserMessage("", []), "message role")
  }
}

fn call_decoder() {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use arguments <- decode.field("arguments", utils.fields_decoder())
  decode.success(tool.Call(id, tool.FunctionCall(name, arguments)))
}
