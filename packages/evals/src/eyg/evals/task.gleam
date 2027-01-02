//// A task is a directory with a prompt and the one value a correct program returns.
////
//// - `prompt.md` is the message given to the model.
//// - `expected.eyg` is a pure program returning the expected value.
//// - `solution.eyg` is a program known to pass, it shows the task is possible.
//// - `files` is copied to the working directory of the program.
//// - `world.eyg` answers the program's requests, see `workspace.World`.
//// - `inputs.eyg` is a list. When it exists the program returns a function and the expected
////   value is a list of what the function returns for each input.
//// - `mistakes` are programs that models wrote for the task which do not parse or type check.

import filepath
import gleam/list
import gleam/result
import gleam/string
import loam/system
import simplifile

pub type Task {
  Task(
    /// Tier and name, for example `small/fizzbuzz`.
    name: String,
    directory: String,
    prompt: String,
    /// Paths are relative to the working directory of the program.
    files: List(#(String, String)),
    has_world: Bool,
    has_inputs: Bool,
    /// The name and code of each program.
    mistakes: List(#(String, String)),
  )
}

pub fn tier(task: Task) {
  string.split(task.name, "/") |> list.first |> result.unwrap("")
}

/// Names of every task that is in, or is, one of the selections.
/// No selection is every task.
pub fn names(
  root: String,
  selections: List(String),
) -> system.Effect(Result(List(String), String)) {
  use tiers <- system.then(entries(root))
  use tiers <- system.try(tiers)
  use groups <- system.map(
    system.traverse(tiers, fn(tier) {
      use tasks <- system.map(entries(filepath.join(root, tier)))
      result.map(tasks, list.map(_, filepath.join(tier, _)))
    }),
  )
  use groups <- result.try(result.all(groups))
  let all = list.flatten(groups) |> list.sort(string.compare)
  let selected = fn(name, selection) {
    name == selection || string.starts_with(name, selection <> "/")
  }
  case list.find(selections, fn(s) { !list.any(all, selected(_, s)) }) {
    Ok(missing) -> Error("no task or tier called " <> missing)
    Error(Nil) if selections == [] -> Ok(all)
    Error(Nil) ->
      Ok(list.filter(all, fn(name) { list.any(selections, selected(name, _)) }))
  }
}

pub fn load(root: String, name: String) -> system.Effect(Result(Task, String)) {
  let directory = filepath.join(root, name)
  use prompt <- system.then(
    system.read_file(filepath.join(directory, "prompt.md")),
  )
  use prompt <- system.try(prompt)
  use files <- system.then(read_all(filepath.join(directory, "files"), ""))
  use files <- system.try(files)
  use mistakes <- system.then(read_all(filepath.join(directory, "mistakes"), ""))
  use mistakes <- system.try(mistakes)
  let exists = fn(name) {
    system.file_info(filepath.join(directory, name)) |> system.map(result.is_ok)
  }
  use has_world <- system.then(exists("world.eyg"))
  use has_inputs <- system.map(exists("inputs.eyg"))
  Ok(Task(
    name:,
    directory:,
    prompt: string.trim(prompt),
    files:,
    has_world:,
    has_inputs:,
    mistakes:,
  ))
}

fn read_all(root, within) {
  use children <- system.then(
    system.read_directory(filepath.join(root, within)),
  )
  case children {
    Error(simplifile.Enoent) -> system.Done(Ok([]))
    Error(reason) -> system.Done(Error(simplifile.describe_error(reason)))
    Ok(children) -> {
      use groups <- system.map(
        system.traverse(list.sort(children, string.compare), fn(child) {
          let path = filepath.join(within, child)
          use info <- system.then(system.file_info(filepath.join(root, path)))
          case info {
            Ok(system.Metadata(simplifile.Directory, _)) -> read_all(root, path)
            _ -> {
              use content <- system.map(
                system.read_file(filepath.join(root, path)),
              )
              result.map(content, fn(content) { [#(path, content)] })
            }
          }
        }),
      )
      result.all(groups) |> result.map(list.flatten)
    }
  }
}

fn entries(path) {
  use children <- system.map(system.read_directory(path))
  children
  |> result.map(list.filter(_, fn(child) { !string.starts_with(child, ".") }))
  |> result.map_error(fn(reason) {
    path <> ": " <> simplifile.describe_error(reason)
  })
}
