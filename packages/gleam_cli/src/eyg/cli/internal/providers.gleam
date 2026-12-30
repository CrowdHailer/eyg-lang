//// A provider is named by its JSON file. Listing names does not load any keys.

import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import loam/os
import ogre/origin
import overlay/llm/provider.{type Llm, Llm, Mistral, Ollama, OpenAI}
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai
import plinthx/node/fs
import plinthx/node/path
import simplifile

pub fn directory(dirs: os.Directories) {
  path.join(dirs.config_dir, "eyg/providers")
}

pub fn list(directory: String) -> Result(List(String), String) {
  use files <- result.try(case simplifile.read_directory(directory) {
    Ok(files) -> Ok(files)
    Error(simplifile.Enoent) -> Ok([])
    Error(_) -> Error("Cannot list " <> directory)
  })
  let names = {
    use file <- list.filter_map(files)
    case string.ends_with(file, ".json"), file {
      False, _ | _, "." <> _ -> Error(Nil)
      True, _ -> {
        use stat <- result.try(
          fs.lstat(path.join(directory, file)) |> result.replace_error(Nil),
        )
        case fs.is_file(stat) {
          True -> Ok(string.drop_end(file, 5))
          False -> Error(Nil)
        }
      }
    }
  }
  Ok(list.sort(names, string.compare))
}

/// Only a discovered name can select a file, even when typed into the picker.
pub fn load(directory: String, name: String) -> Result(Llm, String) {
  use names <- result.try(list(directory))
  use Nil <- result.try(case list.contains(names, name) {
    True -> Ok(Nil)
    False -> Error("Choose a provider from " <> directory)
  })
  let file = path.join(directory, name <> ".json")
  use stat <- result.try(
    fs.lstat(file) |> result.replace_error("Cannot access " <> file),
  )
  use text <- result.try(
    fs.read_utf8(file) |> result.replace_error("Cannot read " <> file),
  )
  // Never include the JSON or decoder input in a diagnostic: it contains the key.
  use llm <- result.try(
    json.parse(text, decoder())
    |> result.replace_error(
      "Invalid provider in "
      <> file
      <> ". Check provider, model, endpoint and api_key.",
    ),
  )
  case llm.provider {
    Ollama(ollama.Config(api_key: None, ..)) -> Ok(llm)
    _ ->
      case fs.nlink(stat) == 1 && fs.mode(stat) % 64 == 0 {
        True -> Ok(llm)
        False ->
          Error(
            file <> " contains an API key. Use a private file with mode 0600.",
          )
      }
  }
}

fn nonempty() {
  use text <- decode.then(decode.string)
  case
    string.trim(text) == ""
    || string.contains(text, "\n")
    || string.contains(text, "\r")
  {
    True -> decode.failure("", "non-empty string")
    False -> decode.success(text)
  }
}

fn decoder() {
  use model <- decode.field("model", nonempty())
  use kind <- decode.field("provider", decode.string)
  let invalid = Llm(Mistral(mistral.Config("")), "")
  case kind {
    "mistral" -> {
      use key <- decode.field("api_key", nonempty())
      decode.success(Llm(Mistral(mistral.Config(key)), model))
    }
    "openai" -> {
      use url <- decode.field("base_url", nonempty())
      use key <- decode.field("api_key", nonempty())
      case openai.config(url, key) {
        Ok(config) -> decode.success(Llm(OpenAI(config), model))
        Error(_) -> decode.failure(invalid, "base_url")
      }
    }
    "ollama" -> {
      use url <- decode.field("origin", nonempty())
      use key <- decode.optional_field(
        "api_key",
        None,
        decode.optional(nonempty()),
      )
      case origin.from_string_strict(url) {
        Ok(origin) ->
          decode.success(Llm(Ollama(ollama.Config(origin, key)), model))
        Error(_) -> decode.failure(invalid, "origin")
      }
    }
    _ -> decode.failure(invalid, "provider")
  }
}
