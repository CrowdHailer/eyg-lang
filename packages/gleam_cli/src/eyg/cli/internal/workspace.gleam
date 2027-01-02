//// Startup grants are chosen by the caller, before project code runs.

import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import loam/os
import loam/system
import loam/workspace_fs as fs
import plinthx/node/path
import simplifile

type Header {
  Header(env: String, url: String, header: String)
}

pub fn load(root, env_file) {
  use dirs <- system.then(os.directories())
  use #(allowed, headers) <- system.try(grants(root, dirs))
  let names = list.append(allowed, list.map(headers, fn(h) { h.env }))
  use environment <- system.then(system.fold(names, dict.new(), copy_env))
  use file_values <- system.try(file_values(root, env_file))
  let values = dict.merge(environment, file_values)
  let masked =
    list.try_fold(headers, #(values, []), fn(acc, rule) {
      case dict.get(values, rule.env) {
        Error(_) -> Ok(acc)
        Ok(value) -> {
          use secret <- result.map(system.header_secret(
            rule.env,
            value,
            rule.url,
            rule.header,
          ))
          #(dict.insert(acc.0, rule.env, rule.env), [secret, ..acc.1])
        }
      }
    })
  use #(environment, secrets) <- system.try(masked)
  system.Done(Ok(system.Workspace(root, environment, secrets)))
}

fn copy_env(allowed, name) {
  use value <- system.map(system.env(name))
  case value {
    None -> allowed
    Some(value) -> dict.insert(allowed, name, value)
  }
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

fn workspace_name(root) {
  case path.separator() {
    "/" -> fs.path(root)
    _ -> string.replace(fs.path(root), ":", "")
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

// Mirror the absolute directory under the host's config directory. Never
// inherit from an ancestor, or accept a grant file inside the workspace.
fn grants(root, dirs: Result(os.Directories, Nil)) {
  case dirs {
    Ok(dirs) -> {
      let file =
        path.join(
          dirs.config_dir,
          "eyg/workspace/" <> workspace_name(root) <> "/config.json",
        )
      case path.is_absolute(dirs.config_dir), inside(root, file) {
        True, None -> read_grants(root, file)
        _, _ -> Ok(#([], []))
      }
    }
    _ -> Ok(#([], []))
  }
}

fn read_grants(root, file) {
  let header = {
    use env <- decode.field("env", decode.string)
    use url <- decode.field("url", decode.string)
    use header <- decode.field("header", decode.string)
    decode.success(Header(env, url, header))
  }
  let decoder = {
    use names <- decode.optional_field(
      "allowEnv",
      [],
      decode.list(decode.string),
    )
    use secrets <- decode.optional_field(
      "headerSecrets",
      [],
      decode.list(header),
    )
    decode.success(#(names, secrets))
  }
  case fs.read_external(root, file) {
    Error(simplifile.Enoent) -> Ok(#([], []))
    Error(_) -> Error("Cannot read workspace grants in " <> file)
    Ok(text) ->
      json.parse(text, decoder)
      |> result.replace_error("Invalid workspace grants in " <> file)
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
