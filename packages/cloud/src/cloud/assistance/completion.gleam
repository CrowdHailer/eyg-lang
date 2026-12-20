//// Ask an llm to continue a chat and stream its completion, see `cloud/system/stream`.

import cloud/system/stream
import gleam/http/request
import gleam/result
import gleam/uri
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream as llm_stream
import overlay/llm/tool

// The longest a completion can take, an llm can think for a while.
const timeout = 600_000

/// The completion of the thread, `partial` is given the completion so far as it arrives.
pub fn stream(
  llm: provider.Llm,
  context: provider.Context,
  thread: chat.History,
  partial: fn(chat.Completion(tool.Call)) -> Nil,
) -> Result(chat.Completion(tool.Call), String) {
  let request = provider.stream_completion_request(llm, context, thread)
  let streamed = {
    use streamed <- result.map(
      stream.fold(request, timeout, llm_stream.new(llm.provider), fn(s, chunk) {
        let s = llm_stream.push(s, chunk)
        partial(s.completion)
        s
      }),
    )
    streamed.completion
  }
  result.map_error(streamed, fn(reason) {
    case reason {
      stream.Status(status:, ..) ->
        case llm_stream.check_status(status) {
          Error(reason) -> reason
          Ok(Nil) -> stream.describe(reason)
        }
      _ ->
        "request to "
        <> uri.to_string(request.to_uri(request))
        <> " failed: "
        <> stream.describe(reason)
    }
  })
}
