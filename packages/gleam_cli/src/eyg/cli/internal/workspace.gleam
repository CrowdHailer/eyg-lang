//// Startup grants are chosen by the caller, before project code runs.

import gleam/dict
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import loam/system
import loam/workspace_fs as fs
import plinthx/node/path

pub fn load(root, env_file) {
  use file_values <- system.try(file_values(root, env_file))
  system.Done(Ok(system.Workspace(root, file_values)))
}

fn file_values(root, env_file) {
  case env_file {
    None -> Ok(dict.new())
    Some(file) -> {
      use text <- result.try(
        read_env_file(root, file)
        |> result.replace_error(
          "Cannot read --env-file. Choose a file under .eyg/env or outside the workspace.",
        ),
      )
      parse_env(text) |> result.map(dict.from_list)
    }
  }
}

fn inside(root, file) {
  let path = path.relative(fs.path(root), file)
  // On Windows a relative path across drives is still absolute.
  case path.is_absolute(path), string.replace(path, path.separator(), "/") {
    True, _ | _, "../" <> _ | _, ".." -> None
    False, relative -> Some(relative)
  }
}

fn read_env_file(root, file) {
  // The short .eyg/env spelling always refers to the selected workspace.
  // Other paths are supplied by the caller relative to their host CWD.
  let normalized = string.replace(file, path.separator(), "/")
  case normalized {
    ".eyg/env/" <> _ | "/.eyg/env/" <> _ | "./.eyg/env/" <> _ ->
      fs.read_env_file(root, normalized)
    _ ->
      case inside(root, file) {
        Some(".eyg/env/" <> _ as relative) -> fs.read_env_file(root, relative)
        None ->
          fs.read_external(root, file)
          |> result.replace_error("Cannot read host file")
        _ -> Error("Expected .eyg/env")
      }
  }
}

@external(javascript, "./workspace_ffi.mjs", "parseEnv")
fn parse_env(text: String) -> Result(List(#(String, String)), String)
