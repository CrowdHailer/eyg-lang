//// Treat a directory as the whole computer, for programs that are not trusted with the rest of it.
////
//// Everything a program does to the computer is a `system.Effect` and `confine` matches on all of them.
//// A new effect will not compile until it has been decided what it can do in a workspace.

import filepath
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import loam/system
import simplifile.{type FileError}
import touch_grass/file_system

pub type Workspace {
  Workspace(
    /// The real path of the directory that programs see as `/`.
    root: String,
    /// The real path of `/.eyg/env`, programs cannot use any file in it.
    env_directory: String,
  )
}

pub fn open(path: String) -> system.Effect(Result(Workspace, String)) {
  use info <- system.then(system.file_info(path))
  use root <- system.then(system.real_path(path))
  case info, root {
    Ok(system.Metadata(kind: simplifile.Directory, ..)), Ok(root)
      if root != "/"
    -> {
      use directory <- system.map(system.real_path(root <> "/.eyg/env"))
      directory
      |> result.map(Workspace(root, _))
      |> result.replace_error("cannot resolve " <> root <> "/.eyg/env")
    }
    _, _ -> system.Done(Error("expected a workspace directory: " <> path))
  }
}

/// Whether a real path is in the workspace.
pub fn contains(workspace: Workspace, path: String) -> Bool {
  within(path, workspace.root)
}

/// Files are found in the root, there is no environment and programs cannot be run.
pub fn confine(
  effect: system.Effect(a),
  workspace: Workspace,
) -> system.Effect(a) {
  case effect {
    system.Done(_) | system.Exit(_) -> effect

    system.Cwd(resume) -> next(resume, workspace)(Ok("/"))
    system.Env(_, resume) -> next(resume, workspace)(None)
    system.Exec(_, resume) ->
      next(resume, workspace)(Error("programs cannot be run in a workspace"))

    system.AppendFileBits(path, bytes, resume) -> {
      use path, next <- file(path, resume, workspace, same)
      system.AppendFileBits(path, bytes, next)
    }
    system.CreateDirectory(path, resume) ->
      file(path, resume, workspace, describe, system.CreateDirectory)
    system.DeleteFile(path, resume) -> {
      // Deleting a link deletes the link, so only the links before it are followed.
      locate(path, workspace, real_parent)
      |> at(resume, workspace, same, system.DeleteFile)
    }
    system.FileInfo(path, resume) ->
      file(path, resume, workspace, same, system.FileInfo)
    system.ReadDirectory(path, resume) ->
      file(path, resume, workspace, same, system.ReadDirectory)
    system.ReadFile(path, resume) -> {
      let describe = system.format_file_error(path, _)
      file(path, resume, workspace, describe, system.ReadFile)
    }
    system.ReadFileRange(path, offset, limit, resume) -> {
      use path, next <- file(path, resume, workspace, same)
      system.ReadFileRange(path, offset, limit, next)
    }
    system.RealPath(path, resume) -> {
      use located <- system.then(locate(path, workspace, system.real_path))
      let path = result.map(located, visible(_, workspace.root))
      next(resume, workspace)(path)
    }
    system.SetPermissions(path, permissions, resume) -> {
      use path, next <- file(path, resume, workspace, describe)
      system.SetPermissions(path, permissions, next)
    }
    system.WriteFile(path, contents, resume) -> {
      use path, next <- file(path, resume, workspace, describe)
      system.WriteFile(path, contents, next)
    }
    system.WriteFileBits(path, bytes, resume) -> {
      use path, next <- file(path, resume, workspace, same)
      system.WriteFileBits(path, bytes, next)
    }

    // These do not use the files, environment or programs of the computer.
    system.Fetch(request, resume) ->
      system.Fetch(request, next(resume, workspace))
    system.FetchStream(request, resume) ->
      system.FetchStream(request, next(resume, workspace))
    system.GenerateKey(resume) -> system.GenerateKey(next(resume, workspace))
    system.Hash(algorithm, bytes, resume) ->
      system.Hash(algorithm, bytes, next(resume, workspace))
    system.Now(resume) -> system.Now(next(resume, workspace))
    system.Prompt(text, resume) -> system.Prompt(text, next(resume, workspace))
    system.Random(max, resume) -> system.Random(max, next(resume, workspace))
    system.ReadChunk(body, resume) ->
      system.ReadChunk(body, next(resume, workspace))
    system.Stdin(resume) -> system.Stdin(next(resume, workspace))
    system.Stdout(text, resume) -> system.Stdout(text, next(resume, workspace))
    system.Wait(duration, resume) ->
      system.Wait(duration, next(resume, workspace))
    system.WriteStderr(text, resume) ->
      system.WriteStderr(text, next(resume, workspace))
    system.WriteStdout(text, resume) ->
      system.WriteStdout(text, next(resume, workspace))
  }
}

fn next(
  resume: fn(b) -> system.Effect(a),
  workspace: Workspace,
) -> fn(b) -> system.Effect(a) {
  fn(value) { confine(resume(value), workspace) }
}

/// Perform an effect on the real path of a file, or fail if it is not in the workspace.
fn file(
  path: String,
  resume: fn(Result(b, e)) -> system.Effect(a),
  workspace: Workspace,
  describe: fn(FileError) -> e,
  perform: fn(String, fn(Result(b, e)) -> system.Effect(a)) -> system.Effect(a),
) -> system.Effect(a) {
  locate(path, workspace, system.real_path)
  |> at(resume, workspace, describe, perform)
}

fn at(
  located: system.Effect(Result(String, FileError)),
  resume: fn(Result(b, e)) -> system.Effect(a),
  workspace: Workspace,
  describe: fn(FileError) -> e,
  perform: fn(String, fn(Result(b, e)) -> system.Effect(a)) -> system.Effect(a),
) -> system.Effect(a) {
  use located <- system.then(located)
  case located {
    Ok(path) -> perform(path, next(resume, workspace))
    Error(reason) -> next(resume, workspace)(Error(describe(reason)))
  }
}

/// Links are followed before the path is checked, a project can contain links to anywhere.
fn locate(path, workspace: Workspace, follow) {
  let path = file_system.resolve_path(Some("/"), path)
  use path <- system.try(result.replace_error(path, simplifile.Einval))
  use path <- system.map(follow(workspace.root <> path))
  use path <- result.try(path)
  // Some filesystems ignore case, `/.EYG/ENV` is the same directory there.
  let hidden =
    within(string.lowercase(path), string.lowercase(workspace.env_directory))
  case contains(workspace, path) && !hidden {
    True -> Ok(path)
    False -> Error(simplifile.Eacces)
  }
}

fn real_parent(path) {
  use parent <- system.map(system.real_path(filepath.directory_name(path)))
  result.map(parent, filepath.join(_, filepath.base_name(path)))
}

/// A real path in the workspace as programs see it.
fn visible(path, root) {
  case string.drop_start(path, string.length(root)) {
    "" -> "/"
    path -> path
  }
}

fn within(path, directory) {
  path == directory || string.starts_with(path, directory <> "/")
}

fn same(reason: FileError) {
  reason
}

const describe = simplifile.describe_error
