//// Chat Completions endpoints share Mistral's JSON and SSE formats.

import gleam/http
import gleam/http/request
import gleam/json
import gleam/result
import gleam/string
import gleam/uri as gleam_uri
import midas/continuation
import overlay/llm/provider/mistral
import overlay/llm/requestx

pub opaque type Config {
  Config(base: request.Request(String), api_key: String)
}

pub fn config(url, api_key) {
  use base <- result.try(
    request.to(url) |> result.replace_error("Invalid API base URL"),
  )
  case base.scheme, base.host {
    http.Https, _ | _, "localhost" | _, "127.0.0.1" -> Ok(Config(base, api_key))
    _, _ -> Error("Use HTTPS for remote providers")
  }
}

pub fn api_key(config: Config) {
  config.api_key
}

pub fn base_url(config: Config) {
  request.to_uri(config.base) |> gleam_uri.to_string
}

pub fn map(config: Config, lookup) {
  use api_key <- continuation.map(lookup(config.api_key))
  Config(..config, api_key:)
}

fn endpoint(config: Config, path) {
  let prefix = case string.ends_with(config.base.path, "/") {
    True -> string.drop_end(config.base.path, 1)
    False -> config.base.path
  }
  config.base
  |> request.set_path(prefix <> path)
  |> requestx.set_bearer_token(config.api_key)
}

pub fn models_request(config) {
  endpoint(config, "/models") |> request.set_body(<<>>)
}

pub fn completion_request(config, model, prompt, history, tools, stream) {
  let fields =
    // TODO move this to openai as I think the spec being followed is openai compatible.
    mistral.chat_request_fields(model, prompt, history, tools, stream)
  let fields = case stream {
    True -> [
      #("stream_options", json.object([#("include_usage", json.bool(True))])),
      ..fields
    ]
    False -> fields
  }
  endpoint(config, "/chat/completions")
  |> request.set_method(http.Post)
  |> requestx.set_json(json.object(fields))
}
