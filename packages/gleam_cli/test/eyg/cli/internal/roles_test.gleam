import eyg/cli/helpers
import eyg/cli/internal/roles
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/sandbox
import loam/system
import plinthx/node/path
import simplifile
import touch_grass/role

pub fn a_missing_role_directory_is_empty_test() {
  use dirs <- helpers.with_config_dir
  assert roles.list(roles.directory(dirs)) == Ok([])
}

pub fn only_named_role_files_in_the_user_directory_are_selectable_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs)
  list.each(["user.eyg", ".hidden.eyg", "other.json"], fn(file) {
    let assert Ok(_) = simplifile.write(path.join(directory, file), "{")
    Nil
  })
  assert roles.list(directory) == Ok(["broken", "reader"])
  let load = roles.load(directory, _, helpers.state())
  let assert system.Done(Ok(None)) = load("user")
  let assert system.Done(Error(_)) = load("../reader")
  let assert #(sandbox.Returned(Error(_)), _) =
    sandbox.run(load("broken"), sandbox)
  let assert #(sandbox.Returned(Ok(Some(reader))), _) =
    sandbox.run(load("reader"), sandbox)
  assert reader.name == "reader"
  assert reader.colour == role.Green
}

pub fn a_role_cannot_use_the_opening_directory_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs)
  let file = path.join(directory, "dynamic.eyg")
  let sandbox =
    helpers.with_role(
      sandbox,
      file,
      "let _ = perform CWD({})
     let p = import \"./shared/policy.eyg\"
     {colour: Blue({}), policy: p.deny_all}",
    )
  let assert #(sandbox.Returned(Error(error)), _) =
    roles.load(directory, "dynamic", helpers.state()) |> sandbox.run(sandbox)
  assert string.contains(error, "CWD")
}
