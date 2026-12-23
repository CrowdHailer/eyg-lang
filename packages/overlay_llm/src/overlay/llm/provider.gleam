import gleam/bit_array
import gleam/dynamic/decode
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None}
import gleam/result
import gleam/uri
import midas/continuation.{type Continuation as K}
import midas/effect
import ogre/origin
import overlay/llm/chat
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai
import overlay/llm/requestx
import overlay/llm/tool

pub type Provider {
  Ollama(ollama.Config)
  Mistral(mistral.Config)
  OpenAI(openai.Config)
}

pub fn map(provider, lookup) {
  case provider {
    OpenAI(config) -> continuation.map(openai.map(config, lookup), OpenAI)
    Ollama(config) -> continuation.map(ollama.map(config, lookup), Ollama)
    Mistral(config) -> continuation.map(mistral.map(config, lookup), Mistral)
  }
}

pub type Llm {
  Llm(provider: Provider, model: String)
}

/// The context before a conversation starts
/// This is loaded once before a conversation starts
/// Different to agent context that might include skills
/// This is driven by the shape of API's that separate tools from prompt
/// 
/// maybe this is better as chat context
pub type Context {
  Context(system_prompt: String, tools: List(tool.Tool))
}

pub fn completion(
  llm: Llm,
  context: Context,
  history: chat.History,
  fetch: effect.Fetch(t),
) -> K(t, Result(chat.Completion(tool.Call), String)) {
  let request = completion_request(llm, context, history)
  use response <- continuation.map(fetch(request))
  case response {
    Ok(response) -> completion_response(llm, response)
    Error(reason) ->
      Error(
        "request to "
        <> uri.to_string(request.to_uri(request))
        <> " failed: "
        <> effect.describe_fetch_error(reason),
      )
  }
}

pub fn completion_request(
  llm: Llm,
  context: Context,
  history: chat.History,
) -> Request(BitArray) {
  let Llm(provider:, model:) = llm
  let Context(system_prompt:, tools:) = context
  case provider {
    OpenAI(config) ->
      openai.completion_request(
        config,
        model,
        system_prompt,
        history,
        tools,
        False,
      )
    Ollama(config) ->
      ollama.completion_request(config, model, system_prompt, history, tools)
    Mistral(config) ->
      mistral.completion_request(config, model, system_prompt, history, tools)
  }
}

pub fn completion_response(
  llm: Llm,
  response: Response(BitArray),
) -> Result(chat.Completion(tool.Call), String) {
  let Llm(provider:, model: _) = llm
  case provider {
    Ollama(_) -> ollama.completion_response(response)
    Mistral(_) | OpenAI(_) -> mistral.completion_response(response)
  }
}

pub fn stream_completion_request(
  llm: Llm,
  context: Context,
  history: chat.History,
) -> Request(BitArray) {
  let Llm(provider:, model:) = llm
  let Context(system_prompt:, tools:) = context
  case provider {
    OpenAI(config) ->
      openai.completion_request(
        config,
        model,
        system_prompt,
        history,
        tools,
        True,
      )
    Ollama(config) ->
      ollama.stream_completion_request(
        config,
        model,
        system_prompt,
        history,
        tools,
      )

    Mistral(config) ->
      mistral.stream_completion_request(
        config,
        model,
        system_prompt,
        history,
        tools,
      )
  }
}

pub fn completion_chunk_parse(
  provider: Provider,
  remaining: BitArray,
  chunk: BitArray,
) -> #(List(chat.Completion(tool.Call)), BitArray) {
  case provider {
    Ollama(..) -> ollama.completion_chunk_parse(remaining, chunk)
    // Bedrock(..) -> bedrock.completion_chunk_parse(remaining, chunk)
    Mistral(..) | OpenAI(..) -> mistral.completion_chunk_parse(remaining, chunk)
  }
}

pub fn models_request(provider) {
  case provider {
    Ollama(config) ->
      origin.to_request(config.origin)
      |> request.set_path("/api/tags")
      |> requestx.maybe(config.api_key, requestx.set_bearer_token)
      |> request.set_body(<<>>)
    Mistral(config) ->
      origin.to_request(origin.https("api.mistral.ai"))
      |> request.set_path("/v1/models")
      |> requestx.set_bearer_token(config.api_key)
      |> request.set_body(<<>>)
    OpenAI(config) -> openai.models_request(config)
  }
}

pub type Model {
  Model(id: String, capabilities: Option(List(String)))
}

pub fn models_response(provider, response: Response(BitArray)) {
  let #(root, field) = case provider {
    Ollama(_) -> #("models", "name")
    Mistral(_) | OpenAI(_) -> #("data", "id")
  }
  let item = {
    use id <- decode.field(field, decode.string)
    use capabilities <- decode.optional_field(
      "capabilities",
      None,
      decode.optional(decode.list(decode.string)),
    )
    decode.success(Model(id, capabilities))
  }
  case response.status {
    200 ->
      json.parse_bits(
        response.body,
        decode.field(root, decode.list(item), decode.success),
      )
      |> result.replace_error("Invalid model list")
    status -> Error("Provider returned HTTP " <> int.to_string(status))
  }
}

/// Remove earlier turns only, never part of the current tool exchange.
pub fn bounded_request(llm, context, history, max_bytes, replay_thinking) {
  let messages = case replay_thinking {
    True -> history
    False -> {
      let #(current, older) = list.split_while(list.reverse(history), not_user)
      let older =
        list.map(older, fn(message) {
          case message {
            chat.AssistantMessage(..) ->
              chat.AssistantMessage(..message, thinking: "")
            _ -> message
          }
        })
      list.reverse(list.append(current, older))
    }
  }
  fit(llm, context, messages, max_bytes, 0)
}

fn not_user(message) {
  case message {
    chat.UserMessage(..) -> False
    _ -> True
  }
}

fn fit(llm, context, history, max_bytes, removed) {
  let request = stream_completion_request(llm, context, history)
  case bit_array.byte_size(request.body) <= max_bytes, history {
    True, _ -> Ok(#(request, removed))
    False, [_, ..rest] -> {
      let #(skipped, remaining) = list.split_while(rest, not_user)
      case remaining {
        [] -> Error("Context too large. Use /clear or shorten the prompt.")
        _ ->
          fit(
            llm,
            context,
            remaining,
            max_bytes,
            removed + 1 + list.length(skipped),
          )
      }
    }
    False, [] -> Error("Context too large")
  }
}
