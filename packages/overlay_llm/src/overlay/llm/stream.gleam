//// Provider streams are framed by lines, which can span arbitrary UTF-8 chunks.

import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import oas/generator/utils
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/stringx
import overlay/llm/tool

pub type Usage {
  Usage(input: Int, output: Int)
}

pub const zero = Usage(0, 0)

pub fn add(a: Usage, b: Usage) {
  Usage(a.input + b.input, a.output + b.output)
}

pub opaque type Fragment {
  Fragment(index: Int, id: String, name: String, arguments: String)
}

pub type Stream {
  Stream(
    provider: provider.Provider,
    completion: chat.Completion(tool.Call),
    remaining: BitArray,
    usage: Usage,
    done: Bool,
    error: String,
    bytes: Int,
    fragments: Dict(Int, Fragment),
  )
}

pub fn new(provider) {
  Stream(provider, chat.fresh(), <<>>, zero, False, "", 0, dict.new())
}

/// Providers send an event of more than 100 bytes for each token, including the reasoning.
/// A long task uses over 60,000 tokens.
const max_bytes = 67_108_864

pub fn push(stream: Stream, chunk: BitArray) {
  let bytes = stream.bytes + bit_array.byte_size(chunk)
  case stream.error, bytes {
    "", n if n > max_bytes ->
      Stream(..stream, error: "Provider response too large")
    "", _ -> {
      let buffer = <<stream.remaining:bits, chunk:bits>>
      let stream = Stream(..stream, bytes:)
      case bit_array.to_string(buffer) {
        Error(_) -> Stream(..stream, remaining: buffer)
        Ok(text) -> {
          let #(lines, remaining) = stringx.chunk_lines(text)
          list.fold(
            lines,
            Stream(..stream, remaining: <<remaining:utf8>>),
            line,
          )
        }
      }
    }
    _, _ -> stream
  }
}

fn line(stream: Stream, raw) {
  let text = string.trim(raw)
  case text, stream.error, stream.done {
    "", _, _ -> stream
    _, err, _ if err != "" -> stream
    _, _, True -> Stream(..stream, error: "Unexpected data after completion")
    _, _, _ ->
      case stream.provider, text {
        provider.Ollama(_), _ -> parse(stream, text, ollama_event())
        _, ":" <> _ -> stream
        _, "data:" <> data ->
          case string.trim(data) {
            "[DONE]" -> finish_calls(stream)
            data -> parse(stream, data, sse_event())
          }
        _, _ -> Stream(..stream, error: "Invalid provider event")
      }
  }
}

fn parse(stream: Stream, text, decoder) {
  case json.parse(text, decoder) {
    Error(_) ->
      Stream(..stream, error: "Invalid provider event or provider error")
    Ok(#(completion, usage, done, reason, parts)) ->
      case reason {
        "length" | "content_filter" ->
          Stream(..stream, error: "Incomplete reply: " <> reason)
        _ ->
          Stream(
            ..stream,
            completion: chat.append_chunks(stream.completion, [completion]),
            usage: add(stream.usage, usage),
            done:,
            fragments: list.fold(parts, stream.fragments, collect),
          )
      }
  }
}

fn ollama_event() {
  use message <- decode.field("message", ollama.message_decoder())
  use done <- decode.optional_field("done", False, decode.bool)
  use reason <- decode.optional_field("done_reason", "", decode.string)
  use input <- decode.optional_field("prompt_eval_count", 0, decode.int)
  use output <- decode.optional_field("eval_count", 0, decode.int)
  decode.success(#(message, Usage(input, output), done, reason, []))
}

fn sse_event() {
  use usage <- decode.optional_field(
    "usage",
    None,
    decode.optional({
      use input <- decode.field("prompt_tokens", decode.int)
      use output <- decode.field("completion_tokens", decode.int)
      decode.success(Usage(input, output))
    }),
  )
  use choices <- decode.field(
    "choices",
    decode.list({
      use reason <- decode.optional_field(
        "finish_reason",
        None,
        decode.optional(decode.string),
      )
      use delta <- decode.field("delta", {
        use content <- decode.optional_field(
          "content",
          None,
          decode.optional(mistral.content_decoder()),
        )
        use calls <- decode.optional_field(
          "tool_calls",
          None,
          decode.optional(decode.list(fragment())),
        )
        decode.success(#(
          string.concat(option.unwrap(content, [])),
          option.unwrap(calls, []),
        ))
      })
      decode.success(#(delta, option.unwrap(reason, "")))
    }),
  )
  case choices, usage {
    [#(#(text, calls), reason), ..], _ ->
      decode.success(#(
        chat.Completion("", text, []),
        option.unwrap(usage, zero),
        False,
        reason,
        calls,
      ))
    [], Some(count) -> decode.success(#(chat.fresh(), count, False, "", []))
    [], None ->
      decode.failure(#(chat.fresh(), zero, False, "", []), "completion")
  }
}

fn fragment() {
  use index <- decode.optional_field("index", 0, decode.int)
  use id <- decode.optional_field("id", None, decode.optional(decode.string))
  use function <- decode.field("function", {
    use name <- decode.optional_field(
      "name",
      None,
      decode.optional(decode.string),
    )
    use args <- decode.optional_field("arguments", "", decode.string)
    decode.success(#(option.unwrap(name, ""), args))
  })
  decode.success(Fragment(index, option.unwrap(id, ""), function.0, function.1))
}

fn collect(parts: Dict(Int, Fragment), part: Fragment) {
  dict.upsert(parts, part.index, fn(old) {
    case old {
      None -> part
      Some(first) ->
        Fragment(
          part.index,
          case first.id {
            "" -> part.id
            id -> id
          },
          first.name <> part.name,
          first.arguments <> part.arguments,
        )
    }
  })
}

fn finish_calls(stream: Stream) {
  let calls =
    stream.fragments
    |> dict.values
    |> list.sort(fn(a, b) { int.compare(a.index, b.index) })
    |> list.try_map(fn(part) {
      case
        part.id,
        part.name,
        json.parse(part.arguments, utils.fields_decoder())
      {
        "", _, _ | _, "", _ | _, _, Error(_) -> Error(Nil)
        id, name, Ok(args) -> Ok(tool.Call(id, tool.FunctionCall(name, args)))
      }
    })
  case calls {
    Ok(calls) ->
      Stream(
        ..stream,
        done: True,
        completion: chat.Completion(..stream.completion, tool_calls: calls),
      )
    Error(_) -> Stream(..stream, error: "Invalid tool call")
  }
}

/// Validate EOF before committing text or running any tools.
pub fn finish(stream: Stream) {
  let final = case bit_array.to_string(stream.remaining) {
    Ok(text) -> line(Stream(..stream, remaining: <<>>), text)
    Error(_) -> Stream(..stream, error: "Invalid UTF-8")
  }
  case final.error, final.done, final.completion {
    "", True, chat.Completion(content: "", tool_calls: [], ..) ->
      Error("Empty reply")
    "", True, _ -> Ok(final)
    "", False, _ -> Error("Incomplete provider stream")
    reason, _, _ -> Error(reason)
  }
}

pub fn check_status(status: Int) -> Result(Nil, String) {
  case status {
    200 -> Ok(Nil)
    401 -> Error("Provider rejected the API token (401).")
    status -> Error("Provider returned HTTP " <> int.to_string(status) <> ".")
  }
}
