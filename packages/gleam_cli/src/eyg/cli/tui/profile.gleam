import eyg/cli/tui/settings
import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import overlay/llm/provider.{type Llm, Llm, Mistral, Ollama, OpenAI}
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai

pub const choices = [
  #("project", "configured provider"),
  #("local", "local Ollama"),
  #("ollama", "Ollama Cloud"),
  #("mistral", "Mistral"),
  #("openai", "OpenAI-compatible"),
]

pub fn choices_for(config: settings.Settings) {
  let extra =
    dict.keys(config.providers)
    |> list.filter(fn(id) { result.is_error(list.key_find(choices, id)) })
    |> list.map(fn(id) { #(id, "OpenAI-compatible") })
  list.append(choices, extra)
}

pub fn connectable(config) {
  list.filter(choices_for(config), fn(item) {
    item.0 != "project" && item.0 != "local"
  })
}

pub fn select(name, project, config: settings.Settings) {
  let item =
    dict.get(config.providers, name) |> result.unwrap(settings.Provider("", ""))
  let model = fn(default) {
    case item.model {
      "" -> default
      id -> id
    }
  }
  case name {
    "project" -> Ok(project)
    "local" -> Ok(Llm(Ollama(ollama.local()), model("llama3.2")))
    "ollama" -> {
      use key <- result.map(settings.key(config, name))
      Llm(Ollama(ollama.cloud(key)), model("glm-5.4:cloud"))
    }
    "mistral" -> {
      use key <- result.map(settings.key(config, name))
      Llm(Mistral(mistral.Config(key)), model("mistral-small-latest"))
    }
    _ -> {
      let endpoint = case item.base_url, name {
        "", "openai" -> Ok("https://api.openai.com/v1")
        "", _ -> Error("Unknown provider or missing settings.baseURL")
        url, _ -> Ok(url)
      }
      use url <- result.try(endpoint)
      use key <- result.try(settings.key(config, name))
      use backend <- result.map(openai.config(url, key))
      Llm(OpenAI(backend), model("gpt-4.1-mini"))
    }
  }
}

pub fn preferred(config: settings.Settings, project) {
  use #(id, model) <- result.try(
    string.split_once(config.model, "/")
    |> result.replace_error("Choose a provider"),
  )
  case id, model {
    "project", _ | _, "" -> Error("Choose a provider")
    _, _ -> {
      use llm <- result.map(select(id, project, config))
      #(id, Llm(..llm, model:))
    }
  }
}

pub fn model_item(model: provider.Model) {
  let hint = case model.capabilities {
    None -> ""
    Some(features) ->
      case list.contains(features, "tools") {
        True -> "tools"
        False -> "no tools advertised"
      }
  }
  #(model.id, hint)
}

pub fn label(name, llm: Llm) {
  case name, llm.provider {
    "project", Ollama(config) -> "Ollama " <> config.origin.host
    "project", Mistral(_) -> "Mistral"
    "project", OpenAI(_) -> "OpenAI-compatible"
    _, _ -> name
  }
}
