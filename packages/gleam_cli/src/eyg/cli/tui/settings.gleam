//// User configuration and credentials are separate from executable project code.

import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json
import gleam/result
import gleam/string
import loam/os
import plinthx/node/fs
import plinthx/node/path

pub type Provider {
  Provider(base_url: String, model: String)
}

pub type Settings {
  Settings(
    model: String,
    providers: Dict(String, Provider),
    limits: Dict(String, Int),
    replay_thinking: Bool,
    data_dir: String,
  )
}

pub fn defaults() {
  Settings("", dict.new(), dict.new(), True, "")
}

pub fn limit(settings: Settings, name, fallback) {
  case dict.get(settings.limits, name) {
    Ok(n) if n > 0 -> n
    _ -> fallback
  }
}

fn read(file, decoder) {
  let raw = case fs.read_utf8(file) {
    Error("ENOENT") -> Ok("{}")
    Error(_) -> Error("Cannot read " <> file)
    Ok(text) -> Ok(text)
  }
  use text <- result.try(raw)
  json.parse(text, decoder)
  |> result.replace_error("Invalid settings in " <> file)
}

pub fn load(dirs: os.Directories) {
  let item = {
    use base_url <- decode.optional_field(
      "settings",
      "",
      decode.optional_field("baseURL", "", decode.string, decode.success),
    )
    use model <- decode.optional_field("model", "", decode.string)
    decode.success(Provider(base_url, model))
  }
  let decoder = {
    use model <- decode.optional_field("model", "", decode.string)
    use providers <- decode.optional_field(
      "providers",
      dict.new(),
      decode.dict(decode.string, item),
    )
    use limits <- decode.optional_field(
      "limits",
      dict.new(),
      decode.dict(decode.string, decode.int),
    )
    use replay <- decode.optional_field("replayThinking", True, decode.bool)
    decode.success(Settings(
      model,
      providers,
      limits,
      replay,
      path.join(dirs.data_dir, "eyg"),
    ))
  }
  read(path.join(dirs.config_dir, "eyg/eyg.json"), decoder)
}

fn auth(settings: Settings) {
  let file = path.join(settings.data_dir, "auth.json")
  let entry = {
    use kind <- decode.field("type", decode.string)
    case kind {
      "api" -> decode.field("key", decode.string, decode.success)
      _ -> decode.failure("", "API key")
    }
  }
  case fs.lstat(file) {
    Error("ENOENT") -> Ok(dict.new())
    Error(_) -> Error("Cannot access auth.json")
    Ok(stat) ->
      case fs.is_file(stat) && fs.nlink(stat) == 1 && fs.mode(stat) % 64 == 0 {
        True -> read(file, decode.dict(decode.string, entry))
        False ->
          Error("auth.json must be a private regular file. Use chmod 600.")
      }
  }
}

pub fn key(settings, name) {
  use keys <- result.try(auth(settings))
  case dict.get(keys, name) {
    Ok(key) if key != "" -> Ok(key)
    _ -> Error("Use /connect to add a key for " <> name)
  }
}

pub fn save(settings: Settings, name, key) {
  let key = string.trim(key)
  case
    key == ""
    || string.contains(key, "\n")
    || string.contains(key, "\r")
    || settings.data_dir == ""
  {
    True -> Error("Enter a single non-empty API key")
    False -> {
      use keys <- result.try(auth(settings))
      let data =
        json.dict(dict.insert(keys, name, key), fn(id) { id }, fn(value) {
          json.object([
            #("type", json.string("api")),
            #("key", json.string(value)),
          ])
        })
        |> json.to_string
      let file = path.join(settings.data_dir, "auth.json")
      let stage = file <> ".tmp"
      use _ <- result.try(fs.mkdir_recursive(settings.data_dir, 0o700))
      use _ <- result.try(fs.write_exclusive(stage, data, 0o600))
      fs.rename(stage, file)
    }
  }
}
