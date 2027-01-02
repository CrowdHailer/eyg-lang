//// Record completions so that an eval can be run again without a model.
////
//// A recording is found by the request and the number of the sample. The same model,
//// prompt and task are never paid for twice and a change to grading needs no model.
//// Only the finished completion is kept, requests hold a key so are never written.

import eyg/evals/attempt.{type Complete}
import eyg/sdk/agent
import filepath
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/json
import gleam/result
import gleam/string
import loam/system
import midas/effect
import oas/generator/utils
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream
import overlay/llm/tool

/// Use the recording if there is one, otherwise ask the provider and record the reply.
pub fn or_record(
  directory: String,
  sample: Int,
  provider: provider.Provider,
  live: Complete,
) -> Complete {
  fn(request: Request(BitArray)) {
    let path = path(directory, sample, request.body)
    use recorded <- system.then(system.read_file(path))
    case recorded {
      Ok(body) -> system.Done(Ok(reply(body)))
      Error(_) -> {
        use started <- system.then(system.now())
        use response <- system.then(live(request))
        use finished <- system.then(system.now())
        case agent.read(provider, response) {
          Ok(#(completion, usage)) -> {
            let body = encode(completion, usage, finished - started)
            use _ <- system.then(system.create_directory(directory))
            use _ <- system.map(system.write_file(path, body))
            // Return what will be read next time so that both runs are the same.
            Ok(reply(body))
          }
          Error(_) -> system.Done(response)
        }
      }
    }
  }
}

/// Only use recordings.
pub fn replay(directory: String, sample: Int) -> Complete {
  fn(request: Request(BitArray)) {
    use recorded <- system.map(
      system.read_file(path(directory, sample, request.body)),
    )
    result.map(recorded, reply)
    |> result.replace_error(effect.NetworkError("not recorded"))
  }
}

/// Try again when the provider is busy or the connection is lost.
/// Waiting a few seconds does not help when the allowance of the account is used.
pub fn retry(live: Complete, attempts: Int) -> Complete {
  fn(request: Request(BitArray)) {
    use response <- system.then(live(request))
    let busy = case response {
      Ok(response) ->
        { response.status == 429 && !used_up(response) }
        || response.status >= 500
      Error(_) -> True
    }
    case busy && attempts > 1 {
      True -> {
        use _ <- system.then(system.wait(10_000))
        retry(live, attempts - 1)(request)
      }
      False -> system.Done(response)
    }
  }
}

/// The provider refuses every request until the allowance of the account is renewed.
pub fn used_up(response: Response(BitArray)) -> Bool {
  case response.status, bit_array.to_string(response.body) {
    429, Ok(text) -> string.contains(text, "usage limit")
    _, _ -> False
  }
}

fn path(directory, sample, body) {
  let sample = <<int.to_string(sample):utf8>>
  let hash =
    crypto.hash(crypto.Sha256, <<sample:bits, "\n", body:bits>>)
    |> bit_array.base16_encode
    |> string.lowercase
  filepath.join(directory, hash <> ".json")
}

fn reply(body) {
  response.new(200) |> response.set_body(<<body:utf8>>)
}

/// A completion that runs a program, for an attempt that starts from it.
pub fn program(code: String) -> Response(BitArray) {
  let arguments = dict.from_list([#("code", utils.String(code))])
  let call = tool.Call("given", tool.FunctionCall("run", arguments))
  encode(chat.Completion("", "", [call]), stream.zero, 0) |> reply
}

/// One event in the format of Ollama, `ms` is not read by the provider.
fn encode(completion, usage: stream.Usage, ms) {
  let chat.Completion(thinking:, content:, tool_calls:) = completion
  let message =
    json.object([
      #("content", json.string(content)),
      #("thinking", json.string(thinking)),
      #("tool_calls", json.array(tool_calls, encode_call)),
    ])
  json.object([
    #("message", message),
    #("done", json.bool(True)),
    #("prompt_eval_count", json.int(usage.input)),
    #("eval_count", json.int(usage.output)),
    #("ms", json.int(ms)),
  ])
  |> json.to_string
}

fn encode_call(call: tool.Call) {
  let function =
    json.object([
      #("name", json.string(call.function.name)),
      #("arguments", utils.fields_to_json(call.function.arguments)),
    ])
  json.object([#("function", function)])
}

/// The directory for a model, so that recordings can be removed together.
pub fn directory(root: String, model: String) -> String {
  filepath.join(root, string.replace(model, ":", "-"))
}
