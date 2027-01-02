//// A provider is named by its JSON file. Listing names does not load any keys.

import eyg/cli/internal/config
import eyg/cli/internal/pretty_json
import glam/doc
import gleam/bool
import gleam/dict
import gleam/dynamic
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import loam/os
import loam/system
import ogre/origin
import overlay/llm/provider.{type Llm, Llm, Mistral, Ollama, OpenAI}
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama
import overlay/llm/provider/openai
import plinthx/node/fs
import plinthx/node/path
import simplifile

pub type Preset {
  Preset(
    id: String,
    label: String,
    model: String,
    endpoint: List(#(String, String)),
  )
}

pub const presets = [
  Preset("mistral", "Mistral", "mistral-small-latest", []),
  Preset(
    "ollama",
    "Ollama Cloud",
    "gemma4:31b",
    [
      #("origin", "https://ollama.com"),
    ],
  ),
  Preset(
    "openai",
    "OpenAI",
    "gpt-4.1-mini",
    [
      #("base_url", "https://api.openai.com/v1"),
    ],
  ),
]

pub fn directory(dirs: os.Directories) {
  path.join(dirs.config_dir, "eyg/providers")
}

pub fn list(directory: String) -> Result(List(String), String) {
  config.file_names(system.Local, directory, ".json")
}

fn file_path(directory, name) {
  case
    !nonempty_line(name)
    || name != string.trim(name)
    || string.starts_with(name, ".")
    || string.contains(name, "/")
    || string.contains(name, "\\")
    || string.contains(name, ":")
    || string.contains(name, "\u{0}")
  {
    True -> Error("Enter a provider name, not a path or hidden file.")
    False -> Ok(path.join(directory, name <> ".json"))
  }
}

pub fn exists(directory: String, name: String) -> Bool {
  file_path(directory, name)
  |> result.try(fs.lstat)
  |> result.map(fs.is_file)
  |> result.unwrap(False)
}

pub fn save(
  directory: String,
  preset: Preset,
  name: String,
  token: String,
  overwrite overwrite: Bool,
) -> Result(Nil, String) {
  use file <- result.try(file_path(directory, name))
  use Nil <- result.try(validate_token(token))
  let fields = [
    #("provider", preset.id),
    #("model", preset.model),
    #("api_key", token),
    ..preset.endpoint
  ]
  let contents =
    fields
    |> list.map(fn(field) { #(field.0, pretty_json.string(field.1)) })
    |> dict.from_list
    |> pretty_json.object
    |> doc.to_string(80)
  use Nil <- result.try(
    fs.mkdir_recursive(directory, 0o700)
    |> result.replace_error("Cannot create the providers directory."),
  )
  // Never overwrite a file that appeared after the name was checked.
  case overwrite {
    False -> fs.write_exclusive(file, contents <> "\n", 0o600)
    True -> replace_profile(file, contents)
  }
  |> result.replace_error("Cannot save the provider file.")
}

pub fn validate_token(token: String) -> Result(Nil, String) {
  case nonempty_line(token) {
    True -> Ok(Nil)
    False -> Error("Enter a token on a single line.")
  }
}

pub fn load(directory: String, name: String) -> Result(Llm, String) {
  read(directory, name) |> result.map(fn(profile) { profile.llm })
}

pub fn set_default_model(
  directory: String,
  name: String,
  model: String,
) -> Result(Nil, String) {
  use <- bool.guard(!nonempty_line(model), Error("Invalid model ID"))
  // Read the current profile so we keep any changes since the session started.
  use profile <- result.try(read(directory, name))
  let error = "Cannot update " <> profile.file
  use fields <- result.try(
    decode.run(profile.fields, pretty_json.fields())
    |> result.replace_error(error),
  )
  let contents =
    fields
    |> dict.insert("model", pretty_json.string(model))
    |> pretty_json.object
    |> doc.to_string(80)
  replace_profile(profile.file, contents) |> result.replace_error(error)
}

fn replace_profile(file, contents) {
  // The profile may contain a key. Write privately before replacing the original.
  let temp = file <> ".tmp"
  use Nil <- result.try(fs.write_exclusive(temp, contents <> "\n", 0o600))
  case fs.rename(temp, file) {
    Ok(Nil) -> Ok(Nil)
    Error(error) -> {
      let _ = simplifile.delete_file(temp)
      Error(error)
    }
  }
}

type Profile {
  Profile(file: String, fields: dynamic.Dynamic, llm: Llm)
}

/// Only a discovered name can select a file, even when typed into the picker.
fn read(directory: String, name: String) -> Result(Profile, String) {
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
  let profile = {
    use llm <- decode.then(decoder())
    use fields <- decode.then(decode.dynamic)
    decode.success(Profile(file, fields, llm))
  }
  use profile <- result.try(
    json.parse(text, profile)
    |> result.replace_error(
      "Invalid provider in "
      <> file
      <> ". Check provider, model, endpoint and api_key.",
    ),
  )
  case profile.llm.provider {
    Ollama(ollama.Config(api_key: None, ..)) -> Ok(profile)
    _ ->
      case fs.nlink(stat) == 1 && fs.mode(stat) % 64 == 0 {
        True -> Ok(profile)
        False ->
          Error(
            file <> " contains an API key. Use a private file with mode 0600.",
          )
      }
  }
}

fn nonempty_line(text) {
  string.trim(text) != ""
  && !string.contains(text, "\n")
  && !string.contains(text, "\r")
}

fn nonempty() {
  use text <- decode.then(decode.string)
  case nonempty_line(text) {
    True -> decode.success(text)
    False -> decode.failure("", "non-empty string")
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
