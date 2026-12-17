//// Stream an Overlay provider from the session's short-lived request worker.

import cloud/compute/agent_session
import gleam/http/request
import gleam/list
import gleam/result
import gleam/uri
import overlay/llm/chat
import overlay/llm/provider

@external(erlang, "overlay_http", "post")
fn post(
  url: String,
  headers: List(#(String, String)),
  body: BitArray,
  initial: a,
  fold: fn(a, BitArray) -> a,
) -> Result(a, String)

pub fn model(
  llm: provider.Llm,
  context: provider.Context,
) -> agent_session.Model {
  fn(history, emit) {
    let req = provider.stream_completion_request(llm, context, history)
    let url = request.to_uri(req) |> uri.to_string
    let fold = fn(acc, bytes) {
      let #(buffer, completion, seen) = acc
      let #(chunks, remaining) =
        provider.completion_chunk_parse(llm.provider, buffer, bytes)
      list.each(chunks, emit)
      #(remaining, chat.append_chunks(completion, chunks), seen || chunks != [])
    }
    use acc <- result.try(post(
      url,
      req.headers,
      req.body,
      #(<<>>, chat.fresh(), False),
      fold,
    ))
    // Flush a final unterminated NDJSON or SSE line.
    case fold(acc, <<"\n":utf8>>) {
      #(<<>>, completion, True) -> Ok(completion)
      _ -> Error("Invalid or empty model stream")
    }
  }
}
