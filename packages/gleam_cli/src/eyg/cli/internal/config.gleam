import eyg/cli/internal/client
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import loam/os
import loam/system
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

/// Discover names without reading credentials or evaluating role definitions.
pub fn file_names(
  directory: String,
  extension: String,
) -> Result(List(String), String) {
  use files <- result.try(case simplifile.read_directory(directory) {
    Ok(files) -> Ok(files)
    Error(simplifile.Enoent) -> Ok([])
    Error(_) -> Error("Cannot list " <> directory)
  })
  let names = {
    use file <- list.filter_map(files)
    case string.ends_with(file, extension), file {
      False, _ | _, "." <> _ -> Error(Nil)
      True, _ -> {
        use stat <- result.try(
          fs.lstat(path.join(directory, file)) |> result.replace_error(Nil),
        )
        case fs.is_file(stat) {
          True -> Ok(string.drop_end(file, string.length(extension)))
          False -> Error(Nil)
        }
      }
    }
  }
  Ok(list.sort(names, string.compare))
}
