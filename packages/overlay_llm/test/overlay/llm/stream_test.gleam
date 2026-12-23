import gleam/bit_array
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai
import overlay/llm/stream

pub fn events_split_across_chunks_test() {
  let stream = stream.new(provider.Ollama(ollama.local()))
  let stream = stream.push(stream, <<"{\"message\":{\"content\":\"Hi":utf8>>)
  assert chat.fresh() == stream.completion
  let stream =
    stream.push(stream, <<
      " there\"}}\n{\"message\":{\"content\":\"!\"}}\n":utf8,
    >>)
  assert chat.Completion("", "Hi there!", []) == stream.completion
  assert <<>> == stream.remaining
}

pub fn each_provider_has_its_events_test() {
  let stream = stream.new(provider.Mistral(mistral.Config("key")))
  let event = "data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n"
  let stream = stream.push(stream, <<event:utf8, "data: [DONE]\n":utf8>>)
  assert "Hi" == stream.completion.content
}

pub fn status_of_a_response_test() {
  assert Ok(Nil) == stream.check_status(200)
  assert Error("Provider rejected the API token (401).")
    == stream.check_status(401)
  assert Error("Provider returned HTTP 500.") == stream.check_status(500)
}

pub fn require_complete_stream_test() {
  let initial = stream.new(provider.Ollama(ollama.local()))
  let partial =
    stream.push(initial, <<"{\"message\":{\"content\":\"half\"}}\n":utf8>>)
  let assert Error(_) = stream.finish(partial)
  let assert Error(_) = stream.finish(stream.push(initial, <<"bad\n":utf8>>))
  let assert Error(_) =
    stream.finish(stream.push(initial, <<"{\"error\":\"quota\"}\n":utf8>>))
  let assert Ok(final) =
    stream.finish(
      stream.push(partial, <<
        "{\"message\":{\"content\":\"way\"},\"done\":true,\"prompt_eval_count\":19,\"eval_count\":2}":utf8,
      >>),
    )
  assert final.completion.content == "halfway"
  assert final.usage == stream.Usage(19, 2)
}

pub fn openai_tools_and_usage_test() {
  let assert Ok(config) =
    openai.config("https://example.test/custom/v1/", "key")
  let backend = provider.OpenAI(config)
  assert provider.models_request(backend).path == "/custom/v1/models"
  let start = stream.new(backend)
  let chunk =
    "data: {\"choices\":[{\"delta\":{\"content\":null,\"tool_calls\":[{\"index\":0,\"id\":\"one\",\"function\":{\"name\":\"run\",\"arguments\":\"{\"}}]}}]}\r\n"
  let end =
    "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"}\"}}]}}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":51,\"completion_tokens\":6}}\ndata: [DONE]"
  let assert Ok(done) =
    start
    |> stream.push(<<chunk:utf8>>)
    |> stream.push(<<end:utf8>>)
    |> stream.finish
  let assert [call] = done.completion.tool_calls
  assert call.id == "one"
  assert call.function.name == "run"
  assert done.usage == stream.Usage(51, 6)
}

pub fn budget_keeps_tool_exchange_intact_test() {
  let llm = provider.Llm(provider.Ollama(ollama.local()), "demo")
  let context = provider.Context("system", [])
  let current = [
    chat.UserMessage("go", []),
    chat.AssistantMessage("thinking", "", []),
    chat.ToolResultMessage("id", "answer", []),
  ]
  let request = provider.stream_completion_request(llm, context, current)
  let max = bit_array.byte_size(request.body)
  let history = [
    chat.UserMessage("older", []),
    chat.AssistantMessage("", "hi", []),
    ..current
  ]
  assert provider.bounded_request(llm, context, history, max, True)
    == Ok(#(request, 2))
  let assert Error(_) =
    provider.bounded_request(llm, context, history, max - 1, True)
}
