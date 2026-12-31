import gleam/bit_array
import gleam/int
import gleam/list
import gleam/string
import loam/platform/computer
import loam/sandbox
import loam/system
import loam/wasi
import simplifile
import touch_grass/source
import touch_grass/wasi_call.{Output}
import touch_grass/wasi_exec.{Input}

@external(javascript, "./wasi_exec_test_ffi.mjs", "withDirectory")
fn with_directory(callback: fn(String) -> a) -> a

/// Run a command in the `project` directory, next to a file that it must not reach.
fn in_project(callback: fn(String, String) -> a) -> a {
  use directory <- with_directory()
  let project = directory <> "/project"
  let assert Ok(Nil) = simplifile.create_directory(project)
  let assert Ok(Nil) = simplifile.write(directory <> "/secret", "secret")
  callback(project, directory <> "/secret")
}

fn fixture() {
  let assert Ok(module) = simplifile.read_bits("test/fixtures/files.wasm")
  module
}

fn run(directory, operations) {
  let assert Ok(Output(0, stdout, <<>>)) =
    wasi.exec(Input(fixture(), operations, directory, <<"input">>))
  let assert Ok(stdout) = bit_array.to_string(stdout)
  stdout |> string.drop_end(1) |> string.split("\n")
}

pub fn read_and_write_files_test() {
  use project, _ <- in_project()
  let assert Ok(Nil) = simplifile.write(project <> "/in", "from host")
  assert run(project, [
      "read,/in", "read,in", "write,out,abcdef", "append,out,gh",
      "seek,out,2,XY", "truncate,out,3", "read,out", "new,out", "read,none",
      "read,in/", "stdin",
    ])
    == [
      "from host", "from host", "ok", "ok", "8 abXYefgh", "ok", "abX",
      "error 20", "error 44", "error 54", "input",
    ]
  assert simplifile.read(project <> "/out") == Ok("abX")
}

pub fn change_directories_test() {
  use project, _ <- in_project()
  assert run(project, [
      "mkdirs,a/b/", "write,a/b/c,1", "write,a/d,2", "list,/", "list,a",
      "read,a/b/../d", "rename,a/d,e", "link,e,f", "read,f", "rmdir,a",
      "remove,a", "clear,a", "remove,e", "list,.", "mkdir,/", "rmdir,.",
      "real,./f",
    ])
    == [
      "ok", "ok", "ok", "a/", "b/ d", "2", "ok", "ok", "2", "error 55",
      "error 31", "ok", "ok", "f", "error 20", "error 28", "/f",
    ]
}

pub fn list_a_directory_larger_than_the_buffer_test() {
  use project, _ <- in_project()
  let operations =
    int.range(from: 0, to: 300, with: [], run: fn(acc, i) {
      ["write,file-with-a-long-name-" <> int.to_string(i) <> ",x", ..acc]
    })
  assert list.unique(run(project, operations)) == ["ok"]
  assert run(project, ["count,."]) == ["300"]
}

pub fn paths_cannot_leave_the_directory_test() {
  use project, secret <- in_project()
  assert run(project, [
      "read,../secret", "read,/../secret", "read,a/../../secret",
      "write,../new,x", "link,../secret,here", "rename,../secret,here",
      "remove,../secret", "list,..",
    ])
    == [
      "error 76", "error 76", "error 44", "error 76", "error 76", "error 76",
      "error 76", "error 76",
    ]
  assert simplifile.read(secret) == Ok("secret")
  assert simplifile.read_directory(project) == Ok([])
}

pub fn links_cannot_leave_the_directory_test() {
  use project, secret <- in_project()
  let link = fn(target, name) {
    let assert Ok(Nil) =
      simplifile.create_symlink(target, project <> "/" <> name)
    Nil
  }
  let assert Ok(Nil) = simplifile.write(project <> "/file", "inside")
  let assert Ok(Nil) = simplifile.create_directory(project <> "/dir")
  link("file", "inside")
  link("../file", "dir/inside")
  link(secret, "absolute")
  link("../secret", "relative")
  link("..", "parent")
  link("../new", "missing")
  link("loop", "loop")
  assert run(project, [
      "read,inside", "read,dir/inside", "read,absolute", "read,relative",
      "read,parent/secret", "write,relative,x", "write,missing,x",
      "write,parent/new,x", "read,loop", "link,relative,copy",
      "symlink,file,link",
    ])
    == [
      "inside", "inside", "error 76", "error 76", "error 76", "error 76",
      "error 76", "error 76", "error 32", "error 58", "error 58",
    ]
  // Removing links does not follow them.
  assert run(project, ["remove,absolute", "remove,parent"]) == ["ok", "ok"]
  assert simplifile.read(secret) == Ok("secret")
}

pub fn times_are_from_the_host_test() {
  use project, _ <- in_project()
  let assert Ok(Nil) = simplifile.write(project <> "/file", "")
  let assert Ok(info) = simplifile.file_info(project <> "/file")
  let assert [modified, now] = run(project, ["modified,file", "now"])
  assert modified == int.to_string(info.mtime_seconds)
  let assert Ok(now) = int.parse(now)
  assert now >= info.mtime_seconds
}

pub fn changes_remain_after_a_trap_test() {
  use project, _ <- in_project()
  assert wasi.exec(Input(fixture(), ["write,out,x", "trap"], project, <<>>))
    == Error("command trapped")
  assert simplifile.read(project <> "/out") == Ok("x")
}

pub fn directory_must_exist_test() {
  use project, secret <- in_project()
  let assert Error("cannot use directory: " <> _) =
    wasi.exec(Input(fixture(), [], project <> "/none", <<>>))
  assert wasi.exec(Input(fixture(), [], secret, <<>>))
    == Error("cannot use directory: not a directory")
}

pub fn directory_is_relative_to_the_source_test() {
  let input = Input(<<>>, [], "../app", <<>>)
  let assert system.WasiExec(requested, _) =
    computer.wasi_exec(source.Host("/project/scripts/build.eyg"), input)
  assert requested.directory == "/project/app"
}

pub fn unavailable_in_the_sandbox_test() {
  let #(outcome, _) =
    system.wasi_exec(Input(fixture(), [], "/", <<>>))
    |> sandbox.run(sandbox.sandbox())
  assert outcome
    == sandbox.Returned(Error("WasiExec is unavailable in the sandbox"))
}
