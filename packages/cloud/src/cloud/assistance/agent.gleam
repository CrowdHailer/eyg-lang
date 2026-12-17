//// The agent is the tool loop, sometimes called the inner loop.
//// The llm is asked to continue a chat, and its completion is streamed.
//// A chat, see `cloud/assistance/chat`, decides when to reply and keeps the messages.

import cloud/system/stream
import gleam/http/request
import gleam/result
import gleam/uri
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream as llm_stream
import overlay/llm/tool

/// What happens as the agent replies.
pub type Event {
  /// The completion streamed so far.
  Streamed(completion: chat.Completion(tool.Call))
  /// A message is added to the chat.
  Added(message: chat.Message(tool.Call))
}

/// Continue the chat with the llm's reply.
/// Each event is given to `update` as it happens.
pub fn reply(
  llm: provider.Llm,
  context: provider.Context,
  history: chat.History,
  update: fn(Event) -> Nil,
) -> Result(Nil, String) {
  use completion <- result.map(
    stream_completion(llm, context, history, fn(completion) {
      update(Streamed(completion))
    }),
  )
  update(Added(chat.from_completion(completion)))
}

// The longest wait for the next part of a completion, an llm can think for a while.
const timeout = 300_000

/// Ask the llm to continue the chat, `partial` is given the completion so far as it arrives.
pub fn stream_completion(
  llm: provider.Llm,
  context: provider.Context,
  history: chat.History,
  partial: fn(chat.Completion(tool.Call)) -> Nil,
) -> Result(chat.Completion(tool.Call), String) {
  let request = provider.stream_completion_request(llm, context, history)
  let streamed = {
    use response <- result.try(stream.send(request, timeout))
    use streamed <- result.map(
      stream.fold(response, llm_stream.new(llm.provider), fn(s, chunk) {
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
