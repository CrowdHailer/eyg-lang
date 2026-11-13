//// Runs `system.Effect` values against an in-memory model of a computer system.
////
//// - File permissions are stored as metadata but do not restrict reads or writes.
//// - Captured stdout is stored newest-first; reverse the list for emission order.
////   `stdout_text` and `stderr_text` preserve exact stream text and newlines.
//// - Key generation uses real randomness, so generated keys vary between runs.
//// - The clock defaults to Unix time zero; random results require explicit fixtures.

import filepath
import gleam/dict.{type Dict}
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import loam/internal/crypto.{generate_key} as _
import loam/sandbox/fs
import loam/system
import midas/effect
import simplifile
import touch_grass/file_system

pub type Sandbox(a) {
  Sandbox(
    cwd: String,
    stdin: List(String),
    prompt_responses: List(Result(String, Nil)),
    keys: List(String),
    stdout: List(String),
    stderr: List(String),
    environment: Dict(String, String),
    now: Int,
    random_values: List(Int),
    file_system: fs.Entry,
    network_state: a,
    network: fn(request.Request(BitArray), a) ->
      #(Result(response.Response(BitArray), effect.FetchError), a),
    /// Answers commands, with the program, arguments and directory.
    commands: fn(String, List(String), String) -> Result(String, #(Int, String)),
  )
}

pub fn sandbox() -> Sandbox(Nil) {
  Sandbox(
    cwd: "/",
    stdin: [],
    // This being separate to stdin is not great but it's not part of an EYG API that I want to keep stable.
    prompt_responses: [],
    keys: [],
    stdout: [],
    stderr: [],
    environment: dict.new(),
    now: 0,
    random_values: [],
    file_system: fs.directory([]),
    network_state: Nil,
    network: fn(_, _) { #(Error(effect.NetworkError("None provided")), Nil) },
    commands: fn(program, _, _) {
      Error(#(127, program <> ": command not found"))
    },
  )
}

/// Answer commands, i.e. a fake git.
pub fn with_commands(
  sandbox: Sandbox(a),
  commands: fn(String, List(String), String) -> Result(String, #(Int, String)),
) -> Sandbox(a) {
  Sandbox(..sandbox, commands:)
}

pub type Outcome(a) {
  Returned(a)
  Exited(Int)
}

pub fn with_env(
  sandbox: Sandbox(a),
  name: String,
  value: String,
) -> Sandbox(a) {
  Sandbox(..sandbox, environment: dict.insert(sandbox.environment, name, value))
}

/// Configure the wall clock in Unix milliseconds.
pub fn with_now(sandbox: Sandbox(a), milliseconds: Int) -> Sandbox(a) {
  Sandbox(..sandbox, now: milliseconds)
}

pub fn with_keys(sandbox: Sandbox(a), keys: List(String)) -> Sandbox(a) {
  Sandbox(..sandbox, keys:)
}

/// Supply random results in consumption order; missing or out-of-range fixtures fail the test.
pub fn with_random_values(
  sandbox: Sandbox(a),
  values: List(Int),
) -> Sandbox(a) {
  Sandbox(..sandbox, random_values: values)
}

/// This sets the CWD as is, it ignores the current cwd
pub fn with_cwd(sandbox: Sandbox(a), cwd: String) -> Sandbox(a) {
  Sandbox(..sandbox, cwd:)
}

pub fn with_stdin(sandbox: Sandbox(a), text: String) -> Sandbox(a) {
  Sandbox(..sandbox, stdin: list.append(sandbox.stdin, [text]))
}

/// Queue a response for `system.prompt`, independently of whole-stream stdin.
/// An empty queue represents EOF (`Ok("")`); `Error(Nil)` simulates a read failure.
pub fn with_prompt_response(
  sandbox: Sandbox(a),
  response: Result(String, Nil),
) -> Sandbox(a) {
  Sandbox(
    ..sandbox,
    prompt_responses: list.append(sandbox.prompt_responses, [response]),
  )
}

pub fn with_files(
  sandbox: Sandbox(a),
  files: List(#(String, String)),
) -> Sandbox(a) {
  list.fold(files, sandbox, fn(sandbox, file) {
    with_file(sandbox, file.0, file.1)
  })
}

/// add a file to the filesystem, needs to be absolute path
pub fn with_file(
  sandbox: Sandbox(a),
  path: String,
  content: String,
) -> Sandbox(a) {
  with_file_bits(sandbox, path, <<content:utf8>>)
}

/// Add binary contents at an absolute fixture path.
pub fn with_file_bits(
  sandbox: Sandbox(a),
  path: String,
  content: BitArray,
) -> Sandbox(a) {
  let #(created, file_system) =
    fs.create_directory(sandbox.file_system, filepath.directory_name(path))
  let assert Ok(Nil) = created
  let #(written, file_system) = fs.write_bits(file_system, path, content)
  let assert Ok(Nil) = written
  Sandbox(..sandbox, file_system:)
}

/// Needs absolute path
pub fn with_directory(sandbox: Sandbox(a), path: String) -> Sandbox(a) {
  let #(created, file_system) = fs.create_directory(sandbox.file_system, path)
  let assert Ok(Nil) = created
  Sandbox(..sandbox, file_system:)
}

/// needs absolute path
pub fn with_permissions(
  sandbox: Sandbox(a),
  path: String,
  permissions: Int,
) -> Sandbox(a) {
  let #(set, file_system) =
    fs.set_permissions(sandbox.file_system, path, permissions)
  let assert Ok(Nil) = set
  Sandbox(..sandbox, file_system:)
}

pub fn with_network(
  sandbox: Sandbox(_),
  network: fn(request.Request(BitArray), a) ->
    #(Result(response.Response(BitArray), effect.FetchError), a),
  network_state: a,
) -> Sandbox(a) {
  Sandbox(..sandbox, network:, network_state:)
}

pub fn save_and_return(sandbox, response) {
  with_network(
    sandbox,
    fn(request, acc) { #(Ok(response), [request, ..acc]) },
    [],
  )
}

fn mutate_file_system(sandbox: Sandbox(a), path, mutate) {
  case file_system.resolve_path(option.Some(sandbox.cwd), path) {
    Error(Nil) -> #(Error(simplifile.Einval), sandbox)
    Ok(path) -> {
      let #(outcome, file_system) = mutate(sandbox.file_system, path)
      #(outcome, Sandbox(..sandbox, file_system:))
    }
  }
}

/// Run a workflow expected to complete normally. Use `run_until_exit` to test process exit.
pub fn run(
  effect: system.Effect(a),
  sandbox: Sandbox(b),
) -> #(Outcome(a), Sandbox(b)) {
  case effect {
    system.Done(value) -> #(Returned(value), sandbox)
    system.SpanStart(_, _, resume) | system.SpanEnd(_, resume) ->
      run(resume(Nil), sandbox)
    system.Acquire(_, resume) ->
      run(resume(Error("Acquire requires the virtual runtime")), sandbox)
    system.Mount(_, resume) ->
      run(resume(Error("Mount requires the virtual runtime")), sandbox)
    system.TemporaryDirectory(resume) -> {
      let names =
        fs.read_directory(sandbox.file_system, "/tmp") |> result.unwrap([])
      let path = "/tmp/eyg-acquire-" <> int.to_string(list.length(names))
      let sandbox = with_directory(sandbox, path)
      run(resume(Ok(path)), sandbox)
    }
    system.Exit(status) -> #(Exited(status), sandbox)
    system.Env(name, resume) ->
      run(
        resume(dict.get(sandbox.environment, name) |> option.from_result),
        sandbox,
      )
    system.Now(resume) -> run(resume(sandbox.now), sandbox)
    system.Random(max, resume) -> {
      let assert [value, ..rest] = sandbox.random_values
      let assert True = case max {
        0 -> value == 0
        max if max > 0 -> value >= 0 && value < max
        _ -> value >= max && value < 0
      }
      run(resume(value), Sandbox(..sandbox, random_values: rest))
    }
    system.FileInfo(path, resume) -> {
      let info =
        file_system.resolve_path(option.Some(sandbox.cwd), path)
        |> result.replace_error(simplifile.Einval)
        |> result.try(fs.file_info(sandbox.file_system, _))
      run(resume(info), sandbox)
    }
    system.ReadFileRange(path, offset, limit, resume) -> {
      let contents =
        file_system.resolve_path(option.Some(sandbox.cwd), path)
        |> result.replace_error(simplifile.Einval)
        |> result.try(fn(path) {
          fs.read_range(sandbox.file_system, path, offset, limit)
        })
      run(resume(contents), sandbox)
    }
    system.WriteFileBits(path, bytes, resume) -> {
      let #(outcome, sandbox) =
        mutate_file_system(sandbox, path, fn(fs, path) {
          fs.write_bits(fs, path, bytes)
        })
      run(resume(outcome), sandbox)
    }
    system.AppendFileBits(path, bytes, resume) -> {
      let #(outcome, sandbox) =
        mutate_file_system(sandbox, path, fn(fs, path) {
          fs.append_bits(fs, path, bytes)
        })
      run(resume(outcome), sandbox)
    }
    system.DeleteFile(path, resume) -> {
      let #(outcome, sandbox) = mutate_file_system(sandbox, path, fs.delete)
      run(resume(outcome), sandbox)
    }
    system.WriteStdout(text, resume) -> {
      let sandbox = Sandbox(..sandbox, stdout: [text, ..sandbox.stdout])
      run(resume(Nil), sandbox)
    }
    system.Sql(_, _, _, resume) ->
      run(resume(Error("the sandbox has no databases")), sandbox)
    system.WriteStderr(text, resume) -> {
      run(resume(Nil), Sandbox(..sandbox, stderr: [text, ..sandbox.stderr]))
    }
    system.Command(program, arguments, directory, resume) ->
      run(resume(sandbox.commands(program, arguments, directory)), sandbox)
    system.CreateDirectory(path, resume) -> {
      let #(outcome, sandbox) =
        mutate_file_system(sandbox, path, fs.create_directory)
      outcome
      |> result.map_error(simplifile.describe_error)
      |> resume
      |> run(sandbox)
    }
    system.Cwd(resume) -> run(resume(Ok(sandbox.cwd)), sandbox)
    system.FetchStream(request, resume) -> {
      run(
        system.Fetch(request, fn(reply) {
          resume(
            result.map(reply, fn(reply) {
              response.set_body(reply, system.Chunks([reply.body]))
            }),
          )
        }),
        sandbox,
      )
    }
    system.ReadChunk(system.Chunks(chunks), resume) ->
      case chunks {
        [] -> run(resume(Ok(#(option.None, system.Chunks([])))), sandbox)
        [chunk, ..rest] ->
          run(resume(Ok(#(option.Some(chunk), system.Chunks(rest)))), sandbox)
      }
    system.ReadChunk(system.Body(_), resume) ->
      run(resume(Error(effect.UnableToReadBody)), sandbox)
    system.Fetch(request, resume) -> {
      let #(response, state) = sandbox.network(request, sandbox.network_state)
      let sandbox = Sandbox(..sandbox, network_state: state)
      response
      |> resume
      |> run(sandbox)
    }
    system.ReadKey(milliseconds, resume) -> {
      case sandbox.keys {
        [key, ..keys] ->
          run(resume(option.Some(key)), Sandbox(..sandbox, keys:))
        [] ->
          run(
            resume(option.None),
            Sandbox(..sandbox, now: sandbox.now + int.max(0, milliseconds)),
          )
      }
    }
    system.GenerateKey(resume) ->
      generate_key()
      |> resume
      |> run(sandbox)
    system.Hash(algorithm, bytes, resume) ->
      system.do_hash(algorithm, bytes)
      |> resume()
      |> run(sandbox)
    system.ReadDirectory(path, resume) -> {
      file_system.resolve_path(option.Some(sandbox.cwd), path)
      |> result.replace_error(simplifile.Einval)
      |> result.try(fs.read_directory(sandbox.file_system, _))
      |> resume
      |> run(sandbox)
    }
    system.ReadFile(path, resume) -> {
      file_system.resolve_path(option.Some(sandbox.cwd), path)
      |> result.replace_error(simplifile.Einval)
      |> result.try(fs.read(sandbox.file_system, _))
      |> result.map_error(fn(error) { system.format_file_error(path, error) })
      |> resume()
      |> run(sandbox)
    }
    system.SetPermissions(path, permissions, resume) -> {
      let #(outcome, sandbox) =
        mutate_file_system(sandbox, path, fn(file_system, path) {
          fs.set_permissions(file_system, path, permissions)
        })
      outcome
      |> result.map_error(simplifile.describe_error)
      |> resume
      |> run(sandbox)
    }
    system.Stdin(resume) -> {
      let #(response, stdin) = case sandbox.stdin {
        [] -> #(Error(""), [])
        [value, ..rest] -> #(Ok(value), rest)
      }
      let sandbox = Sandbox(..sandbox, stdin:)
      run(resume(response), sandbox)
    }
    system.Prompt(text, resume) -> {
      let #(response, remaining) = case sandbox.prompt_responses {
        [] -> #(Ok(""), [])
        [response, ..rest] -> #(response, rest)
      }
      let sandbox =
        Sandbox(..sandbox, prompt_responses: remaining, stdout: [
          text,
          ..sandbox.stdout
        ])
      run(resume(response), sandbox)
    }
    system.Stdout(text, resume) -> {
      let stdout = [text, ..sandbox.stdout]
      let sandbox = Sandbox(..sandbox, stdout:)
      run(resume(Nil), sandbox)
    }
    system.Wait(_, resume) -> run(resume(Nil), sandbox)
    system.WriteFile(path, content, resume) -> {
      let #(outcome, sandbox) =
        mutate_file_system(sandbox, path, fn(file_system, path) {
          fs.write(file_system, path, content)
        })
      outcome
      |> result.map_error(simplifile.describe_error)
      |> resume
      |> run(sandbox)
    }
  }
}
