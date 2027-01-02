//// Treat a directory as the whole computer, for programs that are not trusted with the rest of it.
////
//// Everything a program does to the computer is a `system.Effect` and `confine` matches on all of them.
//// A new effect will not compile until it has been decided what it can do in a workspace.

import filepath
import gleam/dict.{type Dict}
import gleam/http
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import loam/system
import midas/effect
import simplifile.{type FileError}
import touch_grass/file_system

pub type Workspace {
  Workspace(
    /// The real path of the directory that programs see as `/`.
    root: String,
    /// The directory in the workspace that programs start in.
    cwd: String,
    /// The real path of `/.eyg/env`, programs cannot use any file in it or in `.git`.
    env_directory: String,
    env: Dict(String, String),
    /// Variables programs can use without reading, and the hosts that each can be sent to.
    secrets: Dict(String, List(String)),
    /// Hosts that requests can be sent to even if they are on this computer or its networks.
    local: List(String),
  )
}

/// The nearest directory with a `.eyg` in it, from the current directory up.
pub fn find() -> system.Effect(Result(Option(Workspace), String)) {
  use cwd <- system.then(system.cwd())
  use cwd <- system.try(cwd)
  find_from(cwd)
}

fn find_from(directory) {
  use names <- system.then(system.read_directory(directory))
  // A link to a directory that is missing still marks a workspace, otherwise deleting it would be a way out.
  let found = list.contains(result.unwrap(names, []), ".eyg")
  let parent = filepath.directory_name(directory)
  case found {
    True -> system.map(open(directory), result.map(_, Some))
    False if parent == directory -> system.Done(Ok(None))
    False -> find_from(parent)
  }
}

pub fn open(path: String) -> system.Effect(Result(Workspace, String)) {
  use info <- system.then(system.file_info(path))
  use root <- system.then(system.real_path(path))
  case info, root {
    Ok(system.Metadata(kind: simplifile.Directory, ..)), Ok(root)
      if root != "/"
    -> {
      use cwd <- system.then(system.cwd())
      let cwd = case cwd {
        Ok(cwd) ->
          case within(cwd, root) {
            True -> visible(cwd, root)
            False -> "/"
          }
        Error(_) -> "/"
      }
      use directory <- system.map(system.real_path(root <> "/.eyg/env"))
      directory
      |> result.map(Workspace(root, cwd, _, dict.new(), dict.new(), []))
      |> result.replace_error("cannot resolve " <> root <> "/.eyg/env")
    }
    _, _ -> system.Done(Error("expected a workspace directory: " <> path))
  }
}

/// Whether a real path is in the workspace.
pub fn contains(workspace: Workspace, path: String) -> Bool {
  within(path, workspace.root)
}

/// Files are found in the root, the environment is replaced and programs cannot be run.
pub fn confine(
  effect: system.Effect(a),
  workspace: Workspace,
) -> system.Effect(a) {
  case effect {
    system.Done(_) | system.Exit(_) -> effect

    system.Cwd(resume) -> next(resume, workspace)(Ok(workspace.cwd))
    system.Env(name, resume) -> {
      let value = case dict.has_key(workspace.secrets, name) {
        True -> result.replace(dict.get(workspace.env, name), mask(name))
        False -> dict.get(workspace.env, name)
      }
      next(resume, workspace)(option.from_result(value))
    }
    system.Exec(_, resume) ->
      next(resume, workspace)(Error("programs cannot be run in a workspace"))

    system.AppendFileBits(path, bytes, resume) -> {
      use path, next <- change(path, resume, workspace, same)
      system.AppendFileBits(path, bytes, next)
    }
    system.CreateDirectory(path, resume) ->
      change(path, resume, workspace, describe, system.CreateDirectory)
    system.DeleteFile(path, resume) -> {
      // Deleting a link deletes the link, so only the links before it are followed.
      locate(path, workspace, real_parent)
      |> outside_repository(workspace)
      |> system.map(keep_marker(_, workspace))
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
      use path, next <- change(path, resume, workspace, describe)
      system.SetPermissions(path, permissions, next)
    }
    system.WriteFile(path, contents, resume) -> {
      use path, next <- change(path, resume, workspace, describe)
      system.WriteFile(path, contents, next)
    }
    system.WriteFileBits(path, bytes, resume) -> {
      use path, next <- change(path, resume, workspace, same)
      system.WriteFileBits(path, bytes, next)
    }

    system.Fetch(request, resume) ->
      system.then(fetch(request, workspace, 20), next(resume, workspace))
    // The chat uses these to reach the provider in the user's configuration, a program cannot.
    system.FetchOnce(request, local, resume) ->
      system.FetchOnce(request, local, next(resume, workspace))
    system.FetchStream(request, resume) ->
      system.FetchStream(request, next(resume, workspace))

    // These do not use the files, environment, programs or networks of the computer.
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

/// Every redirect is another request, so its host is checked and it has no secrets for other hosts.
fn fetch(
  request: Request(BitArray),
  workspace: Workspace,
  redirects: Int,
) -> system.Effect(Result(Response(BitArray), effect.FetchError)) {
  let host = case request.port {
    Some(port) -> request.host <> ":" <> int.to_string(port)
    None -> request.host
  }
  let local = list.contains(workspace.local, host)
  use response <- system.then(system.fetch_once(
    reveal(request, workspace),
    local,
  ))
  case result.map(response, redirected(request, _)) {
    Ok(Ok(_)) if redirects == 0 ->
      system.Done(Error(effect.NetworkError("too many redirects")))
    Ok(Ok(request)) -> fetch(request, workspace, redirects - 1)
    _ -> system.Done(response)
  }
}

/// The request to make after a redirect, by the rules of `fetch` in a browser.
fn redirected(from: Request(BitArray), response: Response(BitArray)) {
  let method = case response.status, from.method {
    301, http.Post | 302, http.Post -> Ok(http.Get)
    303, http.Head -> Ok(http.Head)
    303, _ -> Ok(http.Get)
    301, method | 302, method | 307, method | 308, method -> Ok(method)
    _, _ -> Error(Nil)
  }
  use method <- result.try(method)
  use location <- result.try(response.get_header(response, "location"))
  use location <- result.try(uri.parse(location))
  use location <- result.try(uri.merge(request.to_uri(from), location))
  use to <- result.map(request.from_uri(location))
  let same_origin =
    #(to.scheme, to.host, to.port) == #(from.scheme, from.host, from.port)
  let headers =
    list.filter(from.headers, fn(header) {
      case string.lowercase(header.0) {
        "authorization" | "cookie" -> same_origin
        "content-" <> _ -> method == from.method
        _ -> True
      }
    })
  let body = case method == from.method {
    True -> from.body
    False -> <<>>
  }
  request.Request(..to, method:, headers:, body:)
}

/// What a program is given in place of a secret.
fn mask(name) {
  "<" <> name <> ">"
}

/// Put secrets in the headers of a request to one of their hosts.
fn reveal(
  request: Request(BitArray),
  workspace: Workspace,
) -> Request(BitArray) {
  use request, name, hosts <- dict.fold(workspace.secrets, request)
  let trusted =
    request.scheme == http.Https && list.contains(hosts, request.host)
  case trusted, dict.get(workspace.env, name) {
    True, Ok(secret) -> {
      let headers =
        list.map(request.headers, fn(header) {
          #(header.0, string.replace(header.1, mask(name), secret))
        })
      request.Request(..request, headers:)
    }
    _, _ -> request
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

/// The same as `file`, for effects that change it.
fn change(
  path: String,
  resume: fn(Result(b, e)) -> system.Effect(a),
  workspace: Workspace,
  describe: fn(FileError) -> e,
  perform: fn(String, fn(Result(b, e)) -> system.Effect(a)) -> system.Effect(a),
) -> system.Effect(a) {
  locate(path, workspace, system.real_path)
  |> outside_repository(workspace)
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
  let path = file_system.resolve_path(Some(workspace.cwd), path)
  use path <- system.try(result.replace_error(path, simplifile.Einval))
  use path <- system.map(follow(workspace.root <> path))
  use path <- result.try(path)
  let hidden =
    within(string.lowercase(path), string.lowercase(workspace.env_directory))
    || list.contains(names(path, workspace), ".git")
  case contains(workspace, path) && !hidden {
    True -> Ok(path)
    False -> Error(simplifile.Eacces)
  }
}

/// The names in a path after the root.
/// Some filesystems ignore case, `/.EYG/ENV` is the same directory there.
fn names(path, workspace: Workspace) {
  string.drop_start(path, string.length(workspace.root))
  |> string.lowercase
  |> string.split("/")
}

/// Git runs the programs in the config and hooks of a repository, and they are never part of a clone.
/// So a program that changes them could run anything the next time you use git.
fn outside_repository(located, workspace: Workspace) {
  use path <- system.then(located)
  use path <- system.try(path)
  use repository <- system.map(
    case list.last(names(path, workspace)) == Ok("head") {
      True -> system.Done(True)
      False -> has_head(filepath.directory_name(path), workspace)
    },
  )
  case repository {
    True -> Error(simplifile.Eacces)
    False -> Ok(path)
  }
}

/// Git can use a directory that is not called `.git` as a repository, but not without a `HEAD`.
fn has_head(directory, workspace) {
  case contains(workspace, directory) {
    True -> {
      use info <- system.then(system.file_info(directory <> "/HEAD"))
      case info {
        Ok(system.Metadata(kind: simplifile.File, ..)) -> system.Done(True)
        _ -> has_head(filepath.directory_name(directory), workspace)
      }
    }
    False -> system.Done(False)
  }
}

/// Without its `.eyg` a directory is not a workspace, so the next program started in it would not be limited.
fn keep_marker(path, workspace: Workspace) {
  use path <- result.try(path)
  let marker = string.lowercase(workspace.root <> "/.eyg")
  case within(marker, string.lowercase(path)) {
    True -> Error(simplifile.Eacces)
    False -> Ok(path)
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
