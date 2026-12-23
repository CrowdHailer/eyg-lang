//// A completion as it is streamed from a provider, one chunk of the response at a time.

import gleam/int
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/tool

/// The completion so far and the end of the response that is not yet a whole event.
pub type Stream {
  Stream(
    provider: provider.Provider,
    completion: chat.Completion(tool.Call),
    remaining: BitArray,
  )
}

/// A stream of a completion from the provider, before the first chunk.
pub fn new(provider: provider.Provider) -> Stream {
  Stream(provider:, completion: chat.fresh(), remaining: <<>>)
}

/// Add the next chunk of the response, it can end part way through an event.
pub fn push(stream: Stream, chunk: BitArray) -> Stream {
  let Stream(provider:, completion:, remaining:) = stream
  let #(completions, remaining) =
    provider.completion_chunk_parse(provider, remaining, chunk)
  let completion = chat.append_chunks(completion, completions)
  Stream(provider:, completion:, remaining:)
}

/// Why the provider is not streaming a completion, from the status of its response.
pub fn check_status(status: Int) -> Result(Nil, String) {
  case status {
    200 -> Ok(Nil)
    401 -> Error("Provider rejected the API token (401).")
    status -> Error("Provider returned HTTP " <> int.to_string(status) <> ".")
  }
}
