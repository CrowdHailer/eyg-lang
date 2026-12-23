//// The llm providers of an organisation, a chat is with one of them by its name.
//// A provider's key is a secret of the organisation, named by the provider, so it is sealed as secrets are.

import gleam/dynamic/decode
import gleam/json
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai
import pog

pub type Provider {
  Provider(name: String, provider: provider.Provider)
}

pub fn provider_decoder() -> decode.Decoder(Provider) {
  use name <- decode.field("name", decode.string)
  use provider <- decode.field("provider", decoder())
  decode.success(Provider(name:, provider:))
}

pub fn provider_to_json(provider: Provider) -> json.Json {
  let Provider(name:, provider:) = provider
  json.object([
    #("name", json.string(name)),
    #("provider", to_json(provider)),
  ])
}

// tokens in providers here are secret keys
// These to_json and decoder are the sub field and need to be public because path is in the name
pub fn to_json(provider: provider.Provider) -> json.Json {
  let fields = case provider {
    provider.OpenAI(config) -> [
      #("provider", json.string("openai")),
      #("api_key", json.string(openai.api_key(config))),
      #("base_url", json.string(openai.base_url(config))),
    ]
    provider.Ollama(ollama.Config(origin:, api_key:)) -> [
      #("provider", json.string("ollama")),
      #("api_key", json.nullable(api_key, json.string)),
      #("origin", json.string(origin.to_string(origin))),
    ]
    provider.Mistral(mistral.Config(api_key:)) -> [
      #("provider", json.string("mistral")),
      #("api_key", json.string(api_key)),
    ]
  }
  json.object(fields)
}

pub fn decoder() -> decode.Decoder(provider.Provider) {
  use provider <- decode.field("provider", decode.string)
  case provider {
    "openai" -> {
      use api_key <- decode.field("api_key", decode.string)
      use url <- decode.field("base_url", decode.string)
      case openai.config(url, api_key) {
        Ok(config) -> decode.success(provider.OpenAI(config))
        Error(_) -> decode.failure(zero, "base_url")
      }
    }
    "ollama" -> {
      use api_key <- decode.field("api_key", decode.optional(decode.string))
      use origin <- decode.field("origin", origin_decoder())
      decode.success(provider.Ollama(ollama.Config(origin:, api_key:)))
    }
    "mistral" -> {
      use api_key <- decode.field("api_key", decode.string)
      decode.success(provider.Mistral(mistral.Config(api_key:)))
    }
    _ -> decode.failure(zero, "provider")
  }
}

const zero = provider.Mistral(mistral.Config(""))

fn origin_decoder() {
  use string <- decode.then(decode.string)
  case origin.from_string_strict(string) {
    Ok(origin) -> decode.success(origin)
    Error(_) -> decode.failure(origin.http(""), "origin")
  }
}

/// Every provider of the organisation, in order of name.
pub fn latest(organisation: String) -> pog.Query(Provider) {
  "SELECT name, payload ->> 'provider'::TEXT FROM (
  SELECT DISTINCT ON (payload->>'name') payload->>'name' AS name, kind, payload
  FROM organisation_events
  WHERE organisation = $1 AND entity_type = 'organisation' AND entity_id = $1
    AND kind IN ('provider_set', 'provider_deleted')
  ORDER BY payload->>'name', seq DESC
) latest
WHERE kind = 'provider_set'
ORDER BY name"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning({
    use name <- decode.field(0, decode.string)
    use provider <- decode.field(1, {
      use payload <- decode.then(decode.string)
      case json.parse(payload, decoder()) {
        Ok(provider) -> decode.success(provider)
        Error(_) -> decode.failure(zero, "provider")
      }
    })
    decode.success(Provider(name, provider))
  })
}
