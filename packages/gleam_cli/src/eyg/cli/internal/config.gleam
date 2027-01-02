import eyg/cli/internal/client
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import loam/os
import loam/system
import loam/workspace_fs
import ogre/origin
import plinthx/node/fs
import plinthx/node/path
import simplifile

pub type Config {
  Config(client: client.Client, dirs: os.Directories)
}

pub fn load() -> system.Effect(Result(Config, Nil)) {
  use configured_origin <- system.then(system.env("EYG_ORIGIN"))
  let origin =
    configured_origin
    |> option.to_result(Nil)
    |> result.try(origin.from_string)
    |> result.unwrap(origin.https("eyg.run"))
  use dirs <- system.then(os.directories())
  use dirs <- system.try(dirs)
  let client = client.Client(origin:)
  system.Done(Ok(Config(client:, dirs:)))
}

/// Workspace programs use the public hub and never derive settings from Env.
pub fn workspace() {
  Config(client.Client(origin.https("eyg.run")), os.Directories("/", "/", "/"))
}

/// Discover names without reading credentials or evaluating role definitions.
pub fn file_names(
  host: system.Host,
  directory: String,
  extension: String,
) -> Result(List(String), String) {
  let entries = case host {
    system.Local -> simplifile.read_directory(directory)
    system.Workspace(root:, ..) -> workspace_fs.read_directory(root, directory)
  }
  use files <- result.try(case entries {
    Ok(files) -> Ok(files)
    Error(simplifile.Enoent) -> Ok([])
    Error(_) -> Error("Cannot list " <> directory)
  })
  let names = {
    use file <- list.filter_map(files)
    case string.ends_with(file, extension), file {
      False, _ | _, "." <> _ -> Error(Nil)
      True, _ -> {
        let regular = case host {
          system.Local ->
            fs.lstat(path.join(directory, file))
            |> result.map(fs.is_file)
            |> result.unwrap(False)
          system.Workspace(root:, ..) ->
            case workspace_fs.file_info(root, directory <> "/" <> file) {
              Ok(#(simplifile.File, _)) -> True
              _ -> False
            }
        }
        case regular {
          True -> Ok(string.drop_end(file, string.length(extension)))
          False -> Error(Nil)
        }
      }
    }
  }
  Ok(list.sort(names, string.compare))
}
