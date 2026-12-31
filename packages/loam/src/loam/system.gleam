import envoy
import gleam/crypto as gcrypto
import gleam/fetch
import gleam/fetchx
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
import loam/internal/crypto
import loam/internal/process as child
import loam/internal/wasm
import midas/effect
import shellout
import simplifile
import touch_grass/exec
import touch_grass/process
import touch_grass/wasi_exec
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
  /// Run a foreground command and wait for its complete output.
  Exec(exec.Input, fn(Result(exec.Output, String)) -> Effect(a))
  WasiExec(wasi_exec.Input, fn(Result(wasi_exec.Output, String)) -> Effect(a))
  SpawnWasm(
    wasi_exec.Input,
    Option(String),
    fn(Result(process.Response, String)) -> Effect(a),
  )
  Process(process.Request, fn(Result(process.Response, String)) -> Effect(a))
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
    WasiExec(input, resume) ->
      WasiExec(input, fn(value) { then(resume(value), func) })
    SpawnWasm(input, display, resume) ->
      SpawnWasm(input, display, fn(value) { then(resume(value), func) })
    Process(input, resume) ->
      Process(input, fn(value) { then(resume(value), func) })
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
  use scope <- child.with_scope
  run_loop(scope, effect)
}

fn run_loop(scope: child.Scope, effect: Effect(a)) -> Promise(a) {
  case effect {
    Done(value) -> promise.resolve(value)
    Exit(status) -> {
      use Nil <- promise.await(child.close(scope))
      shellout.exit(status)
      panic as "the process did not stop"
    }
    AppendFileBits(path, bytes, resume) ->
      run_loop(scope, resume(simplifile.append_bits(path, bytes)))
    DeleteFile(path, resume) -> run_loop(scope, resume(simplifile.delete(path)))
    Env(name, resume) ->
      run_loop(scope, resume(envoy.get(name) |> option.from_result))
    Exec(input, resume) -> {
      use answer <- promise.await(child.exec(scope, input))
      run_loop(scope, resume(answer))
    }
    WasiExec(input, resume) -> {
      use answer <- promise.await(wasm.run(
        scope,
        input,
        wasi_exec.default_limits,
      ))
      run_loop(scope, resume(answer))
    }
    SpawnWasm(input, display, resume) -> {
      use answer <- promise.await(wasm.spawn(
        scope,
        input,
        display,
        wasi_exec.default_limits,
      ))
      run_loop(scope, resume(result.map(answer, process.Text)))
    }
    Process(input, resume) -> {
      use answer <- promise.await(child.perform(scope, input))
      run_loop(scope, resume(answer))
    }
    FileInfo(path, resume) -> {
      let result =
        simplifile.file_info(path)
        |> result.map(fn(info) {
          Metadata(simplifile.file_info_type(info), info.size)
        })
      run_loop(scope, resume(result))
    }
    Now(resume) -> {
      let #(seconds, nanos) =
        timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
      run_loop(scope, resume(seconds * 1000 + nanos / 1_000_000))
    }
    Random(max, resume) -> run_loop(scope, resume(int.random(max)))
    ReadFileRange(path, offset, limit, resume) -> {
      let result = case offset < 0 || limit < 0 {
        True -> Error(simplifile.Einval)
        False -> read_at_offset(path, offset, limit)
      }
      run_loop(scope, resume(result))
    }
    WriteFileBits(path, bytes, resume) ->
      run_loop(scope, resume(simplifile.write_bits(path, bytes)))
    WriteStdout(text, resume) -> run_loop(scope, resume(io.print(text)))
    WriteStderr(text, resume) -> run_loop(scope, resume(io.print_error(text)))
    GenerateKey(resume) -> run_loop(scope, resume(crypto.generate_key()))
    Fetch(request, resume) -> {
      use response <- promise.await(do_fetch(request))
      run_loop(scope, resume(response))
    }
    FetchStream(request, resume) -> {
      use response <- promise.await(do_fetch_stream(request, Ok))
      run_loop(scope, resume(response))
    }
    ReadChunk(body, resume) -> {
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

      run_loop(scope, resume(chunk))
    }
    CreateDirectory(path, resume) ->
      run_loop(scope, resume(do_create_directory(path)))
    Cwd(resume) -> run_loop(scope, resume(do_cwd()))
    Hash(algorithm, bytes, resume) ->
      run_loop(scope, resume(do_hash(algorithm, bytes)))
    ReadDirectory(path, resume) ->
      run_loop(scope, resume(simplifile.read_directory(path)))
    ReadFile(path, resume) -> run_loop(scope, resume(do_read_file(path)))
    WriteFile(path, contents, resume) ->
      run_loop(scope, resume(do_write_file(path, contents)))
    SetPermissions(path, permissions, resume) ->
      run_loop(scope, resume(do_set_permissions(path, permissions)))
    Stdin(resume) -> run_loop(scope, resume(read_stdin()))
    Prompt(text, resume) -> run_loop(scope, resume(input.input(text)))
    Stdout(text, resume) -> run_loop(scope, resume(io.println(text)))
    Wait(duration, resume) -> {
      use response <- promise.await(promise.wait(duration))
      run_loop(scope, resume(response))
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

fn do_fetch(request) {
  use response <- promise.map(fetchx.send_bits(request))
  result.map_error(response, fetch_error)
}

/// Run a stream with optional host request options such as an abort signal.
pub fn run_stream(
  request,
  resume,
  prepare: fn(fetch.FetchRequest) -> Result(fetch.FetchRequest, String),
) {
  use response <- promise.await(do_fetch_stream(request, prepare))
  run(resume(response))
}

fn do_fetch_stream(request, prepare) {
  case prepare(fetch.bitarray_request_to_fetch_request(request)) {
    Error(reason) -> promise.resolve(Error(effect.NetworkError(reason)))
    Ok(request) -> {
      use response <- promise.map(fetch.raw_send(request))
      response
      |> result.map(fetch.from_fetch_response)
      |> result.try(stream_response)
      |> result.map_error(fetch_error)
    }
  }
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
