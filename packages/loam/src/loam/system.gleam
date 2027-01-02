import envoy
import gleam/crypto as gcrypto
import gleam/dict.{type Dict}
import gleam/fetch
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/io
import gleam/javascript/promise.{type Promise}
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/time/timestamp
import input
import kryptos/eddsa
import loam/exec
import loam/internal/crypto
import loam/workspace_fs
import midas/effect
import shellout
import simplifile
import touch_grass/exec as exec_effect
import untethered/keypair

pub type Metadata {
  Metadata(kind: simplifile.FileType, size: Int)
}

// This exists for testing as the runner can be defined straight away.
pub type Effect(a) {
  Done(a)
  AppendFileBits(
    String,
    BitArray,
    fn(Result(Nil, simplifile.FileError)) -> Effect(a),
  )
  CreateDirectory(String, fn(Result(Nil, String)) -> Effect(a))
  Cwd(fn(Result(String, String)) -> Effect(a))
  DeleteFile(String, fn(Result(Nil, simplifile.FileError)) -> Effect(a))
  Env(String, fn(Option(String)) -> Effect(a))
  /// Run a program on the host, see `loam/exec`.
  Exec(exec_effect.Input, fn(Result(exec_effect.Output, String)) -> Effect(a))
  Exit(Int)
  FileInfo(String, fn(Result(Metadata, simplifile.FileError)) -> Effect(a))
  Fetch(
    Request(BitArray),
    fn(Result(Response(BitArray), effect.FetchError)) -> Effect(a),
  )
  /// Fetch a response without waiting for its body, read it with `ReadChunk`.
  FetchStream(
    Request(BitArray),
    fn(Result(Response(Body), effect.FetchError)) -> Effect(a),
  )
  GenerateKey(
    fn(keypair.Keypair(eddsa.PrivateKey, eddsa.PublicKey)) -> Effect(a),
  )
  Hash(effect.HashAlgorithm, BitArray, fn(BitArray) -> Effect(a))
  Now(fn(Int) -> Effect(a))
  Prompt(String, fn(Result(String, Nil)) -> Effect(a))
  Random(Int, fn(Int) -> Effect(a))
  ReadDirectory(
    String,
    fn(Result(List(String), simplifile.FileError)) -> Effect(a),
  )
  /// The next chunk of a body and the rest of it, or nothing once it has all been read.
  ReadChunk(
    Body,
    fn(Result(Option(#(BitArray, Body)), effect.FetchError)) -> Effect(a),
  )
  ReadFile(String, fn(Result(String, String)) -> Effect(a))
  ReadFileRange(
    path: String,
    offset: Int,
    limit: Int,
    resume: fn(Result(BitArray, simplifile.FileError)) -> Effect(a),
  )
  SetPermissions(String, Int, fn(Result(Nil, String)) -> Effect(a))
  Stdin(fn(Result(String, String)) -> Effect(a))
  Stdout(String, fn(Nil) -> Effect(a))
  Wait(Int, fn(Nil) -> Effect(a))
  WriteFile(String, String, fn(Result(Nil, String)) -> Effect(a))
  WriteFileBits(
    String,
    BitArray,
    fn(Result(Nil, simplifile.FileError)) -> Effect(a),
  )
  WriteStdout(String, fn(Nil) -> Effect(a))
  WriteStderr(String, fn(Nil) -> Effect(a))
}

/// The body of a response, read a chunk at a time as it arrives.
pub opaque type Body {
  Arriving(fetch.BodyReader)
  Arrived(BitArray)
}

/// A body that has already arrived, it is read in one chunk.
pub fn body(bits: BitArray) -> Body {
  Arrived(bits)
}

pub fn append_file_bits(path, contents) {
  AppendFileBits(path, contents, Done)
}

pub fn delete_file(path) {
  DeleteFile(path, Done)
}

pub fn env(name) {
  Env(name, Done)
}

pub fn exec(input) {
  Exec(input, Done)
}

pub fn exit(status) {
  Exit(status)
}

pub fn file_info(path) {
  FileInfo(path, Done)
}

pub fn now() {
  Now(Done)
}

pub fn random(max) {
  Random(max, Done)
}

/// Read up to `limit` bytes at a byte offset. EOF returns an empty array;
/// negative offsets or limits return `Einval` when the effect runs.
pub fn read_file_range(path, offset, limit) {
  ReadFileRange(path, offset, limit, Done)
}

pub fn write_file_bits(path, contents) {
  WriteFileBits(path, contents, Done)
}

/// Write exact text without adding a newline.
pub fn write_stdout(text) {
  WriteStdout(text, Done)
}

/// Write exact text to standard error without adding a newline.
pub fn write_stderr(text) {
  WriteStderr(text, Done)
}

pub fn wait(milliseconds) {
  Wait(milliseconds, Done)
}

pub fn generate_key() {
  GenerateKey(Done)
}

pub fn fetch(
  request: Request(BitArray),
) -> Effect(Result(Response(BitArray), effect.FetchError)) {
  Fetch(request, Done)
}

pub fn fetch_stream(
  request: Request(BitArray),
) -> Effect(Result(Response(Body), effect.FetchError)) {
  FetchStream(request, Done)
}

pub fn read_chunk(
  body: Body,
) -> Effect(Result(Option(#(BitArray, Body)), effect.FetchError)) {
  ReadChunk(body, Done)
}

/// Read a body that has arrived, chunks of a body that is arriving are read by the runner.
pub fn read_arrived(body: Body) -> Result(Option(#(BitArray, Body)), Nil) {
  case body {
    Arrived(<<>>) -> Ok(None)
    Arrived(bits) -> Ok(Some(#(bits, Arrived(<<>>))))
    Arriving(_) -> Error(Nil)
  }
}

pub fn create_directory(path) {
  CreateDirectory(path, Done)
}

pub fn cwd() {
  Cwd(Done)
}

pub fn hash(algorithm, bytes) {
  Hash(algorithm, bytes, Done)
}

pub fn read_directory(path) {
  ReadDirectory(path, Done)
}

pub fn read_file(path) {
  ReadFile(path, Done)
}

pub fn write_file(path, contents) {
  WriteFile(path, contents, Done)
}

pub fn set_permissions(path, permissions) {
  SetPermissions(path, permissions, Done)
}

pub fn stdin() {
  Stdin(Done)
}

/// Display a prompt without a newline and read interactive terminal input.
/// Unlike `stdin`, this does not wait for the entire input stream to end.
/// The driver strips trailing newlines; EOF returns `Ok("")`.
pub fn prompt(text: String) -> Effect(Result(String, Nil)) {
  Prompt(text, Done)
}

/// Print a line, including a trailing newline.
pub fn stdout(text) {
  Stdout(text, Done)
}

pub fn then(effect: Effect(a), func: fn(a) -> Effect(b)) -> Effect(b) {
  case effect {
    Done(value) -> func(value)
    Exit(status) -> Exit(status)
    AppendFileBits(path, bytes, resume) ->
      AppendFileBits(path, bytes, fn(result) { then(resume(result), func) })
    DeleteFile(path, resume) ->
      DeleteFile(path, fn(result) { then(resume(result), func) })
    Env(name, resume) -> Env(name, fn(value) { then(resume(value), func) })
    Exec(input, resume) -> Exec(input, fn(value) { then(resume(value), func) })
    FileInfo(path, resume) ->
      FileInfo(path, fn(result) { then(resume(result), func) })
    Now(resume) -> Now(fn(value) { then(resume(value), func) })
    Prompt(text, resume) ->
      Prompt(text, fn(value) { then(resume(value), func) })
    Random(max, resume) -> Random(max, fn(value) { then(resume(value), func) })
    ReadFileRange(path, offset, limit, resume) ->
      ReadFileRange(path, offset, limit, fn(result) {
        then(resume(result), func)
      })
    WriteFileBits(path, bytes, resume) ->
      WriteFileBits(path, bytes, fn(result) { then(resume(result), func) })
    WriteStdout(text, resume) ->
      WriteStdout(text, fn(value) { then(resume(value), func) })
    WriteStderr(text, resume) ->
      WriteStderr(text, fn(value) { then(resume(value), func) })
    GenerateKey(resume) ->
      GenerateKey(fn(keypair) { then(resume(keypair), func) })
    Fetch(request, resume) ->
      Fetch(request, fn(response) { then(resume(response), func) })
    FetchStream(request, resume) ->
      FetchStream(request, fn(response) { then(resume(response), func) })
    ReadChunk(body, resume) ->
      ReadChunk(body, fn(chunk) { then(resume(chunk), func) })
    CreateDirectory(path, resume) ->
      CreateDirectory(path, fn(response) { then(resume(response), func) })
    Cwd(resume) -> Cwd(fn(response) { then(resume(response), func) })
    Hash(algorithm, bytes, resume) ->
      Hash(algorithm, bytes, fn(output) { then(resume(output), func) })
    ReadDirectory(path, resume) ->
      ReadDirectory(path, fn(response) { then(resume(response), func) })
    ReadFile(path, resume) ->
      ReadFile(path, fn(response) { then(resume(response), func) })
    WriteFile(path, contents, resume) ->
      WriteFile(path, contents, fn(response) { then(resume(response), func) })
    SetPermissions(path, permissions, resume) ->
      SetPermissions(path, permissions, fn(response) {
        then(resume(response), func)
      })
    Stdin(resume) -> Stdin(fn(response) { then(resume(response), func) })
    Stdout(text, resume) ->
      Stdout(text, fn(response) { then(resume(response), func) })
    Wait(timeout, resume) ->
      Wait(timeout, fn(response) { then(resume(response), func) })
  }
}

pub fn map(effect: Effect(a), func: fn(a) -> b) -> Effect(b) {
  then(effect, fn(value) { Done(func(value)) })
}

pub fn traverse(items: List(a), func: fn(a) -> Effect(b)) -> Effect(List(b)) {
  case items {
    [] -> Done([])
    [item, ..rest] -> {
      use value <- then(func(item))
      use values <- map(traverse(rest, func))
      [value, ..values]
    }
  }
}

/// Reduce a list of items into a single value by applying an accumulator and each item an effectful function.
pub fn fold(items: List(a), acc: b, func: fn(b, a) -> Effect(b)) -> Effect(b) {
  case items {
    [] -> Done(acc)
    [item, ..rest] -> {
      use acc <- then(func(acc, item))
      fold(rest, acc, func)
    }
  }
}

pub fn each(effects: List(Effect(Nil))) -> Effect(Nil) {
  case effects {
    [] -> Done(Nil)
    [effect, ..effects] -> {
      use Nil <- then(effect)
      each(effects)
    }
  }
}

pub fn try(
  result: Result(a, b),
  then: fn(a) -> Effect(Result(c, b)),
) -> Effect(Result(c, b)) {
  case result {
    Ok(value) -> then(value)
    Error(reason) -> Done(Error(reason))
  }
}

pub fn run(effect: Effect(a)) -> Promise(a) {
  run_on(Local, effect)
}

/// Host authority is fixed for the whole computation, including asynchronous
/// continuations. Policies may narrow it but cannot switch hosts.
pub type Host {
  Local
  Workspace(
    root: workspace_fs.Root,
    environment: Dict(String, String),
    secrets: List(HeaderSecret),
  )
}

pub fn run_on(host: Host, effect: Effect(a)) -> Promise(a) {
  case effect, host {
    Done(value), _ -> promise.resolve(value)
    Exit(status), _ -> {
      shellout.exit(status)
      panic as "the process did not stop"
    }
    AppendFileBits(path, bytes, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.append_file_bits(root, path, bytes)))
    AppendFileBits(path, bytes, resume), Local ->
      run_on(host, resume(simplifile.append_bits(path, bytes)))
    DeleteFile(path, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.delete_file(root, path)))
    DeleteFile(path, resume), Local ->
      run_on(host, resume(simplifile.delete(path)))
    Env(name, resume), Workspace(environment:, ..) ->
      run_on(host, resume(dict.get(environment, name) |> option.from_result))
    Env(name, resume), Local ->
      run_on(host, resume(envoy.get(name) |> option.from_result))
    Exec(_, resume), Workspace(..) ->
      run_on(host, resume(Error("Exec is unavailable in workspaces")))
    Exec(input, resume), Local -> run_on(host, resume(exec.run(input)))
    FileInfo(path, resume), Workspace(root:, ..) ->
      run_on(
        host,
        resume(
          workspace_fs.file_info(root, path)
          |> result.map(fn(info) { Metadata(info.0, info.1) }),
        ),
      )
    FileInfo(path, resume), Local -> {
      let result =
        simplifile.file_info(path)
        |> result.map(fn(info) {
          Metadata(simplifile.file_info_type(info), info.size)
        })
      run_on(host, resume(result))
    }
    Now(resume), _ -> {
      let #(seconds, nanos) =
        timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
      run_on(host, resume(seconds * 1000 + nanos / 1_000_000))
    }
    Random(max, resume), _ -> run_on(host, resume(int.random(max)))
    ReadFileRange(path, offset, limit, resume), Workspace(root:, ..) ->
      run_on(
        host,
        resume(workspace_fs.read_file_range(root, path, offset, limit)),
      )
    ReadFileRange(path, offset, limit, resume), Local -> {
      let result = case offset < 0 || limit < 0 {
        True -> Error(simplifile.Einval)
        False -> read_at_offset(path, offset, limit)
      }
      run_on(host, resume(result))
    }
    WriteFileBits(path, bytes, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.write_file_bits(root, path, bytes)))
    WriteFileBits(path, bytes, resume), Local ->
      run_on(host, resume(simplifile.write_bits(path, bytes)))
    WriteStdout(text, resume), _ -> run_on(host, resume(io.print(text)))
    WriteStderr(text, resume), _ -> run_on(host, resume(io.print_error(text)))
    GenerateKey(resume), _ -> run_on(host, resume(crypto.generate_key()))
    Fetch(request, resume), _ -> {
      use response <- promise.await(do_fetch(host, request))
      run_on(host, resume(response))
    }
    FetchStream(request, resume), _ -> run_stream(host, request, resume, Ok)

    ReadChunk(body, resume), _ -> {
      use chunk <- promise.await(case body {
        Arriving(reader) -> {
          use chunk <- promise.map(fetch.read_chunk(reader))

          result.map(
            chunk,
            option.map(_, fn(bits) { #(bits, Arriving(reader)) }),
          )
          |> result.map_error(fetch_error)
        }
        Arrived(<<>>) -> promise.resolve(Ok(None))
        Arrived(bits) -> promise.resolve(Ok(Some(#(bits, Arrived(<<>>)))))
      })

      run_on(host, resume(chunk))
    }
    CreateDirectory(path, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.create_directory(root, path)))
    CreateDirectory(path, resume), Local ->
      run_on(host, resume(do_create_directory(path)))
    Cwd(resume), Workspace(root:, ..) ->
      run_on(host, resume(Ok(workspace_fs.cwd(root))))
    Cwd(resume), Local -> run_on(host, resume(do_cwd()))
    Hash(algorithm, bytes, resume), _ ->
      run_on(host, resume(do_hash(algorithm, bytes)))
    ReadDirectory(path, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.read_directory(root, path)))
    ReadDirectory(path, resume), Local ->
      run_on(host, resume(simplifile.read_directory(path)))
    ReadFile(path, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.read_file(root, path)))
    ReadFile(path, resume), Local -> run_on(host, resume(do_read_file(path)))
    WriteFile(path, contents, resume), Workspace(root:, ..) ->
      run_on(host, resume(workspace_fs.write_file(root, path, contents)))
    WriteFile(path, contents, resume), Local ->
      run_on(host, resume(do_write_file(path, contents)))
    SetPermissions(path, permissions, resume), Workspace(root:, ..) ->
      run_on(
        host,
        resume(workspace_fs.set_permissions(root, path, permissions)),
      )
    SetPermissions(path, permissions, resume), Local ->
      run_on(host, resume(do_set_permissions(path, permissions)))
    Stdin(resume), _ -> run_on(host, resume(read_stdin()))
    Prompt(text, resume), _ -> run_on(host, resume(input.input(text)))
    Stdout(text, resume), _ -> run_on(host, resume(io.println(text)))
    Wait(duration, resume), _ -> {
      use response <- promise.await(promise.wait(duration))
      run_on(host, resume(response))
    }
  }
}

fn do_create_directory(path) {
  simplifile.create_directory_all(path)
  |> result.map_error(simplifile.describe_error)
}

fn do_cwd() {
  simplifile.current_directory()
  |> result.map_error(simplifile.describe_error)
}

pub fn do_hash(algorithm, bytes) {
  let algorithm = case algorithm {
    effect.Sha1 -> gcrypto.Sha1
    effect.Sha256 -> gcrypto.Sha256
    effect.Sha384 -> gcrypto.Sha384
    effect.Sha512 -> gcrypto.Sha512
  }
  gcrypto.hash(algorithm, bytes)
}

fn prepare_request(host, request) {
  let build = fn() { fetch.bitarray_request_to_fetch_request(request) }
  case host {
    Local -> Ok(build())
    Workspace(secrets:, ..) -> workspace_request(build, secrets)
  }
}

/// A host-only credential for one exact HTTPS request. EYG sees only the name.
pub type HeaderSecret

@external(javascript, "./system_ffi.mjs", "headerSecret")
pub fn header_secret(
  name: String,
  value: String,
  url: String,
  header: String,
) -> Result(HeaderSecret, String)

// A redirect would send policy-injected headers to an unchecked destination.
@external(javascript, "./system_ffi.mjs", "workspaceRequest")
fn workspace_request(
  build: fn() -> fetch.FetchRequest,
  secrets: List(HeaderSecret),
) -> Result(fetch.FetchRequest, String)

fn send(host, request, prepare) {
  case prepare_request(host, request) |> result.try(prepare) {
    Error(reason) -> promise.resolve(Error(effect.NetworkError(reason)))
    Ok(request) -> {
      use response <- promise.map(fetch.raw_send(request))
      response
      |> result.map(fetch.from_fetch_response)
      |> result.map_error(fetch_error)
    }
  }
}

fn do_fetch(host, request) {
  use response <- promise.try_await(send(host, request, Ok))
  use response <- promise.map(fetch.read_bytes_body(response))
  result.map_error(response, fetch_error)
}

/// Run a stream with optional host request options such as an abort signal.
pub fn run_stream(
  host,
  request,
  resume,
  prepare: fn(fetch.FetchRequest) -> Result(fetch.FetchRequest, String),
) {
  use response <- promise.await(send(host, request, prepare))
  let response =
    result.try(response, fn(response) {
      stream_response(response) |> result.map_error(fetch_error)
    })
  run_on(host, resume(response))
}

fn stream_response(response: Response(fetch.FetchBody)) {
  // HEAD and responses such as 204 can have a null body rather than a stream.
  case has_response_body(response.body) {
    False -> Ok(response.set_body(response, Arrived(<<>>)))
    True -> {
      use reader <- result.map(fetch.stream_body(response))
      response.set_body(response, Arriving(reader))
    }
  }
}

// remove this once gleam_fetch handles null body in response properly.
@external(javascript, "./system_ffi.mjs", "hasResponseBody")
fn has_response_body(response: fetch.FetchBody) -> Bool

fn fetch_error(reason) {
  case reason {
    fetch.NetworkError(reason) -> effect.NetworkError(reason)
    fetch.UnableToReadBody | fetch.InvalidJsonBody -> effect.UnableToReadBody
  }
}

fn do_write_file(path, contents) {
  simplifile.write(path, contents)
  |> result.map_error(simplifile.describe_error)
}

fn do_set_permissions(path, permissions) {
  simplifile.set_permissions_octal(path, permissions)
  |> result.map_error(simplifile.describe_error)
}

pub fn format_file_error(path: String, err: simplifile.FileError) -> String {
  let #(description, hint) = case err {
    simplifile.Enoent -> #(
      "no such file: " <> path,
      "check the path and that the file exists, relative to the current working directory",
    )
    simplifile.Eisdir -> #(
      "expected a file but found a directory: " <> path,
      "pass the path to a source file, not a directory",
    )
    simplifile.Eacces -> #(
      "permission denied reading: " <> path,
      "check the file is readable by the current user",
    )
    _ -> #(
      "could not read " <> path <> ": " <> simplifile.describe_error(err),
      "check the path is correct and readable",
    )
  }
  "error: " <> description <> "\nhint: " <> hint
}

fn do_read_file(file) {
  simplifile.read(file)
  |> result.map_error(fn(err) { format_file_error(file, err) })
}

@external(javascript, "./system_ffi.mjs", "readStdin")
pub fn read_stdin() -> Result(String, String)

@external(javascript, "./internal/file_ffi.mjs", "readAtOffset")
fn read_at_offset(
  path: String,
  offset: Int,
  limit: Int,
) -> Result(BitArray, simplifile.FileError)
