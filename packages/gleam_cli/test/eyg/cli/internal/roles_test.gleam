import eyg/cli/helpers
import eyg/cli/internal/roles
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/os
import loam/sandbox
import loam/system
import plinthx/node/path
import simplifile
import touch_grass/role

@external(javascript, "node:fs", "mkdtempSync")
fn temporary_directory(prefix: String) -> String

pub fn with_roles(run) {
  let assert Ok(cwd) = simplifile.current_directory()
  let root = temporary_directory(path.join(cwd, "build/roles-"))
  let dirs = os.Directories(..helpers.config.dirs, config_dir: root)
  let directory = roles.directory(dirs)
  assert roles.list(directory) == Ok([])
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let assert Ok(_) =
    simplifile.write(
      path.join(directory, "reader.eyg"),
      "let p = import \"./shared/policy.eyg\"
    {colour: Green({}), policy: p.read_only([\"/library\"])}",
    )
  let assert Ok(_) = simplifile.write(path.join(directory, "broken.eyg"), "{")
  let assert Ok(policy) =
    simplifile.read("../../eyg_packages/overlay/policy.eyg")
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/project")
    |> sandbox.with_file("/project/out", "original")
    |> sandbox.with_file(path.join(directory, "shared/policy.eyg"), policy)
  let Nil = run(dirs, sandbox)
  let assert Ok(_) = simplifile.delete(root)
  Nil
}

pub fn only_named_role_files_in_the_user_directory_are_selectable_test() {
  use dirs, sandbox <- with_roles
  let directory = roles.directory(dirs)
  list.each(["user.eyg", ".hidden.eyg", "other.json"], fn(file) {
    let assert Ok(_) = simplifile.write(path.join(directory, file), "{")
    Nil
  })
  assert roles.list(directory) == Ok(["broken", "reader"])
  let load = roles.load(directory, _, helpers.state())
  let assert system.Done(Ok(None)) = load("user")
  let assert system.Done(Error(_)) = load("../reader")
  let assert system.Done(Error(_)) = load("broken")
  let assert #(sandbox.Returned(Ok(Some(reader))), _) =
    sandbox.run(load("reader"), sandbox)
  assert reader.name == "reader"
  assert reader.colour == role.Green
}

pub fn a_role_cannot_use_the_opening_directory_test() {
  use dirs, sandbox <- with_roles
  let directory = roles.directory(dirs)
  let file = path.join(directory, "dynamic.eyg")
  let assert Ok(_) =
    simplifile.write(
      file,
      "let _ = perform CWD({})
     let p = import \"./shared/policy.eyg\"
     {colour: Blue({}), policy: p.deny_all}",
    )
  let assert #(sandbox.Returned(Error(error)), _) =
    roles.load(directory, "dynamic", helpers.state()) |> sandbox.run(sandbox)
  assert string.contains(error, "CWD")
}
