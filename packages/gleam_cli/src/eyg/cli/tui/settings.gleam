//// User preferences for the TUI. Providers live in their own directory.

import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json
import gleam/result
import loam/os
import plinthx/node/fs
import plinthx/node/path

pub type Settings {
  Settings(limits: Dict(String, Int), replay_thinking: Bool)
}

pub fn defaults() {
  Settings(dict.new(), True)
}

pub fn limit(settings: Settings, name, fallback) {
  case dict.get(settings.limits, name) {
    Ok(n) if n > 0 -> n
    _ -> fallback
  }
}

pub fn load(dirs: os.Directories) {
  let file = path.join(dirs.config_dir, "eyg/eyg.json")
  let decoder = {
    use limits <- decode.optional_field(
      "limits",
      dict.new(),
      decode.dict(decode.string, decode.int),
    )
    use replay <- decode.optional_field("replayThinking", True, decode.bool)
    decode.success(Settings(limits, replay))
  }
  case fs.read_utf8(file) {
    Error("ENOENT") -> Ok(defaults())
    Error(_) -> Error("Cannot read " <> file)
    Ok(text) ->
      json.parse(text, decoder)
      |> result.replace_error("Invalid settings in " <> file)
  }
}
