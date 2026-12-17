import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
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
