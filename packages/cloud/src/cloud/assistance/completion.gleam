//// Ask an llm to continue a chat and stream its completion, see `cloud/system/stream`.
//// A busy provider is asked again and failures are described as the CLI's agent does, see `eyg/cli/tui/agent`.

import cloud/system/stream
import gleam/erlang/process
import gleam/http/request
import gleam/int
import gleam/list
import gleam/result
import gleam/uri
import midas/effect
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream as llm_stream
import overlay/llm/tool

// The longest wait for the next part of a completion, the CLI's default `idleMs`.
const idle = 30_000

/// The completion of the thread, `partial` is given the completion so far as it arrives.
pub fn stream(
  llm: provider.Llm,
  prompt: String,
  thread: chat.History,
  partial: fn(chat.Completion(tool.Call)) -> Nil,
) -> Result(chat.Completion(tool.Call), String) {
  provider.stream_completion_request(llm, prompt, thread, agent.tools())
  |> send(llm.provider, partial, True)
}

fn send(request, provider, partial, retry) {
  let streamed =
    stream.fold(request, idle, llm_stream.new(provider), fn(s, chunk) {
      let s = llm_stream.push(s, chunk)
      case s.error {
        "" -> {
          partial(s.completion)
          list.Continue(s)
        }
        _ -> list.Stop(s)
      }
    })
  case streamed {
    Ok(s) -> llm_stream.finish(s) |> result.map(fn(final) { final.completion })
    Error(stream.Status(status:, headers:, ..)) -> {
      let delay = retry_after(headers)
      let busy = list.contains([429, 502, 503, 504], status)
      case retry && busy && delay >= 0 && delay <= 3000 {
        True -> {
          process.sleep(delay)
          send(request, provider, partial, False)
        }
        False ->
          case llm_stream.check_status(status) {
            Error(reason) -> Error(reason)
            Ok(Nil) -> Error("Missing response")
          }
      }
    }
    Error(stream.Failed(reason)) ->
      Error(
        "request to "
        <> uri.to_string(request.to_uri(request))
        <> " failed: "
        <> effect.describe_fetch_error(reason),
      )
    Error(stream.TimedOut) -> Error("Provider timed out")
  }
}

// Milliseconds to wait before asking again.
fn retry_after(headers) {
  case list.key_find(headers, "retry-after") {
    Error(Nil) -> 500
    Ok(value) -> int.parse(value) |> result.unwrap(4) |> int.multiply(1000)
  }
}
