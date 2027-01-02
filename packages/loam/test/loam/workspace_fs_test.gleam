import gleam/dict
import gleam/javascript/promise
import gleam/list
import gleam/option.{None, Some}
import loam/system
import loam/workspace_fs as fs
import simplifile
import touch_grass/exec

@external(javascript, "node:fs", "mkdtempSync")
fn temporary_directory(prefix: String) -> String

fn with_workspace(run) {
  let assert Ok(cwd) = simplifile.current_directory()
  let base = temporary_directory(cwd <> "/build/workspace-")
  let directory = base <> "/project"
  let assert Ok(_) = simplifile.create_directory(directory)
  let assert Ok(root) = fs.open(directory)
  let Nil = run(root, base)
  let assert Ok(_) = simplifile.delete(base)
  Nil
}

pub fn virtual_paths_and_binary_io_test() {
  use root, _ <- with_workspace
  assert fs.create_directory(root, "/sub/deep") == Ok(Nil)
  assert fs.create_directory(root, "/sub") == Ok(Nil)
  assert fs.read_directory(root, "/") == Ok(["sub"])
  assert fs.write_file_bits(root, "/sub/file", <<255, 1>>) == Ok(Nil)
  assert fs.append_file_bits(root, "./sub//file", <<2>>) == Ok(Nil)
  assert fs.read_file_range(root, "sub/file", 1, 10) == Ok(<<1, 2>>)
  assert fs.read_file_range(root, "sub/file", -1, 10)
    == Error(simplifile.Einval)
  assert fs.file_info(root, "/sub/file") == Ok(#(simplifile.File, 3))
  assert fs.write_file(root, "/sub/file", "ok") == Ok(Nil)
  assert fs.read_file(root, "sub/file") == Ok("ok")
  assert fs.set_permissions(root, "sub/file", 0o600) == Ok(Nil)
  assert fs.delete_file(root, "sub/file") == Ok(Nil)
  assert fs.delete_file(root, "sub/deep") == Ok(Nil)
  let assert Error(_) = fs.write_file(root, "sub/missing/", "oops")
  assert fs.read_directory(root, "sub") == Ok([])
  let assert Error(_) = fs.delete_file(root, "/")
  Nil
}

fn assert_read_only(root, path) {
  let assert Error(_) = fs.write_file(root, path, "oops")
  let assert Error(_) = fs.write_file_bits(root, path, <<0>>)
  let assert Error(_) = fs.append_file_bits(root, path, <<0>>)
  let assert Error(_) = fs.set_permissions(root, path, 0o600)
  let assert Error(_) = fs.create_directory(root, path)
  let assert Error(_) = fs.delete_file(root, path)
  Nil
}

fn assert_denied(root, path) {
  let assert Error(_) = fs.read_file(root, path)
  let assert Error(_) = fs.read_file_range(root, path, 0, 10)
  let assert Error(_) = fs.read_directory(root, path)
  let assert Error(_) = fs.file_info(root, path)
  assert_read_only(root, path)
}

pub fn rejects_traversal_and_links_before_io_test() {
  use root, base <- with_workspace
  let project = fs.path(root)
  let outside = base <> "/outside"
  let assert Ok(_) = simplifile.write(outside, "safe")
  let assert Ok(_) = simplifile.create_symlink(base, project <> "/alias")
  let assert Ok(_) = simplifile.create_symlink(outside, project <> "/link")
  let assert Ok(_) = simplifile.write(project <> "/inside", "safe")
  let assert Ok(_) = simplifile.create_symlink("inside", project <> "/local")
  let assert Ok(_) = simplifile.write(project <> "/original", "inside")
  let assert Ok(_) =
    simplifile.create_link(project <> "/original", project <> "/hard")
  list.each(
    [
      "../outside",
      "/../outside",
      "/bad\u{0}",
      "..\\outside",
      "bad:name",
      "/alias",
      "/alias/outside",
      "/link",
      "/local",
      "hard",
      "original",
    ],
    assert_denied(root, _),
  )
  let assert Error(_) = fs.read_file(root, outside)
  let assert Error(_) = fs.write_file(root, "/alias/new", "oops")
  assert simplifile.read(outside) == Ok("safe")
  assert simplifile.read(base <> "/new") == Error(simplifile.Enoent)
}

pub fn special_files_are_not_workspace_files_test() {
  case simplifile.link_info("/dev/null") {
    Error(_) -> Nil
    Ok(_) -> {
      let assert Ok(root) = fs.open("/dev")
      let assert Error(_) = fs.file_info(root, "null")
      let assert Error(_) = fs.read_file_range(root, "null", 0, 1)
      Nil
    }
  }
}

pub fn git_is_hidden_and_eyg_is_read_only_at_any_depth_test() {
  use root, _ <- with_workspace
  use prefix <- list.each(["/", "/sub/"])
  let host = fs.path(root) <> prefix
  let assert Ok(_) = simplifile.create_directory_all(host <> ".git")
  let assert Ok(_) = simplifile.write(host <> ".git/config", "git")
  let assert Error(_) = fs.open(host <> ".git")
  let assert Ok(_) = simplifile.create_directory_all(host <> ".eyg/empty")
  let assert Ok(_) = simplifile.write(host <> ".eyg/policy", "policy")
  assert fs.read_directory(root, prefix) == Ok([".eyg"])
  assert_denied(root, prefix <> ".git")
  assert_denied(root, prefix <> ".git/config")
  assert fs.read_file(root, prefix <> ".eyg/policy") == Ok("policy")
  assert fs.file_info(root, prefix <> ".eyg/policy")
    == Ok(#(simplifile.File, 6))
  list.each([".eyg", ".eyg/empty", ".eyg/policy", ".eyg/new"], fn(name) {
    assert_read_only(root, prefix <> name)
  })
  assert fs.write_file(root, prefix <> ".gitignore", "ok") == Ok(Nil)
  assert fs.create_directory(root, prefix <> ".eyg-extra/env") == Ok(Nil)
}

pub fn env_is_hidden_even_in_nested_workspaces_test() {
  use root, _ <- with_workspace
  let project = fs.path(root)
  let env = project <> "/.eyg/env"
  let assert Ok(_) = simplifile.create_directory_all(env)
  let assert Ok(_) = simplifile.write(env <> "/local", "TOKEN=secret")
  let assert Ok(_) = simplifile.create_symlink(env, project <> "/alias")
  let assert Error(_) = fs.open(env)
  let assert Ok(_) = simplifile.create_directory_all(project <> "/sub/.eyg/env")
  let assert Ok(_) =
    simplifile.write(project <> "/sub/.eyg/env/test", "private")
  assert fs.read_directory(root, "/.eyg") == Ok([])
  assert fs.read_directory(root, "sub/.eyg") == Ok([])
  list.each(
    [
      "/.eyg/env",
      "/.eyg/./env/local",
      ".eyg//env/local",
      "/alias/local",
      "sub/.eyg/env/test",
    ],
    assert_denied(root, _),
  )
  let assert Error(_) = fs.delete_file(root, "/.eyg")
  let assert Error(_) = fs.delete_file(root, "/sub")
  assert fs.read_env_file(root, ".eyg/env/local") == Ok("TOKEN=secret")
  let assert Ok(_) = simplifile.create_symlink("local", env <> "/linked")
  let assert Error(_) = fs.read_env_file(root, ".eyg/env/linked")
  let assert Error(_) = fs.read_env_file(root, ".eyg/env/../../outside")
  Nil
}

pub fn host_paths_reject_links_in_any_component_test() {
  use root, base <- with_workspace
  let project = fs.path(root)
  let assert Ok(_) = simplifile.create_symlink(project, base <> "/alias")
  let assert Error(_) = fs.open(base <> "/alias")
  let assert Ok(_) = simplifile.create_directory(project <> "/nested")
  let assert Error(_) = fs.open(base <> "/alias/nested")
  let assert Ok(_) = simplifile.write(base <> "/hidden", "secret")
  let assert Ok(_) =
    simplifile.create_symlink(base <> "/hidden", base <> "/link")
  assert fs.read_external(root, base <> "/hidden") == Ok("secret")
  let assert Error(_) = fs.read_external(root, base <> "/link")
  Nil
}

pub fn a_suspended_effect_keeps_the_same_workspace_test() {
  let assert Ok(root) = fs.open("test")
  let host = system.Workspace(root, dict.from_list([#("KEY", "value")]), [])
  let task = {
    use Nil <- system.then(system.wait(1))
    use cwd <- system.then(system.cwd())
    use home <- system.then(system.env("HOME"))
    use key <- system.then(system.env("KEY"))
    use outside <- system.then(system.read_file("/gleam.toml"))
    use exec <- system.map(system.exec(exec.Input("true", [], "/", [])))
    #(cwd, home, key, outside, exec)
  }
  use outcome <- promise.map(system.run_on(host, task))
  let assert #(Ok("/"), None, Some("value"), Error(_), Error(_)) = outcome
  Nil
}
