import cloud/compute/streaming
import gleam/bit_array
import gleam/erlang/process
import gleam/list
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama

fn context() {
  provider.Context(system_prompt: "", tools: [])
}

fn llm() {
  provider.Llm(provider.Ollama(ollama.local()), "fixture")
}

/// Fold the chunks as if they arrived from the network.
fn replay(chunks) {
  fn(_url, _headers, _body, initial, fold) {
    Ok(
      list.fold(chunks, initial, fn(acc, chunk) {
        fold(acc, bit_array.from_string(chunk))
      }),
    )
  }
}

pub fn chunks_split_across_lines_test() {
  let deltas = process.new_subject()
  let model =
    streaming.model_with(
      replay([
        "{\"message\":{\"content\":\"Hel",
        "lo\"}}\n{\"message\":{\"content\":\" there\"}}",
      ]),
      llm(),
      context(),
    )
  let result = model([], process.send(deltas, _))
  assert Ok(chat.Completion("", "Hello there", [])) == result
  assert Ok(chat.Completion("", "Hello", [])) == process.receive(deltas, 0)
  assert Ok(chat.Completion("", " there", [])) == process.receive(deltas, 0)
}

pub fn empty_stream_is_an_error_test() {
  let model = streaming.model_with(replay([]), llm(), context())
  assert Error("Invalid or empty model stream") == model([], fn(_) { Nil })
}

pub fn failed_request_test() {
  let post = fn(_url, _headers, _body, _initial, _fold) {
    Error("Model returned HTTP 500")
  }
  let model = streaming.model_with(post, llm(), context())
  assert Error("Model returned HTTP 500") == model([], fn(_) { Nil })
}
