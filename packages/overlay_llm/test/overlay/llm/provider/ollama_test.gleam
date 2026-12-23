import gleam/bit_array
import gleam/dict
import gleam/http/response
import gleam/string
import overlay/llm/chat
import overlay/llm/provider/ollama
import overlay/llm/tool

pub fn error_response_includes_body_test() {
  let response =
    response.new(401)
    |> response.set_body(<<"{\"error\":\"unauthorized\"}":utf8>>)
  assert ollama.completion_response(response)
    == Error("unexpected status: 401 {\"error\":\"unauthorized\"}")
}

pub fn error_response_without_body_test() {
  let response = response.new(500) |> response.set_body(<<>>)
  assert ollama.completion_response(response) == Error("unexpected status: 500")
}

pub fn chunk_split_inside_character_test() {
  let line = "{\"message\":{\"content\":\"é\"}}\n"
  let assert <<first:bytes-size(24), rest:bits>> = <<line:utf8>>
  let assert #([], remaining) = ollama.completion_chunk_parse(<<>>, first)
  let assert #([completion], <<>>) =
    ollama.completion_chunk_parse(remaining, rest)
  assert completion.content == "é"
}

pub fn error_event_is_returned_as_content_test() {
  let assert #([completion], <<>>) =
    ollama.completion_chunk_parse(<<>>, <<
      "{\"error\":\"model not found\"}\n":utf8,
    >>)
  assert completion.content == "Error: model not found"
}

pub fn native_tool_results_follow_call_order_test() {
  let call = fn(name) { tool.Call("", tool.FunctionCall(name, dict.new())) }
  let history = [
    chat.AssistantMessage("", "", [call("first"), call("second")]),
    chat.ToolResultMessage("", "one", []),
    chat.ToolResultMessage("", "two", []),
    chat.AssistantMessage("", "", [call("unused")]),
    chat.UserMessage("new turn", []),
    chat.ToolResultMessage("", "orphan", []),
  ]
  let request =
    ollama.completion_request(ollama.local(), "demo", "", history, [])
  let assert Ok(body) = bit_array.to_string(request.body)
  let assert [_, first, second] = string.split(body, "\"tool_name\":")
  assert string.starts_with(first, "\"first\"")
  assert string.starts_with(second, "\"second\"")
}
