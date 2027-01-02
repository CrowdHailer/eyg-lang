import eyg/cli/helpers
import eyg/cli/internal/roles
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/sandbox
import plinthx/node/path
import touch_grass/role

pub fn a_missing_role_directory_is_empty_test() {
  let assert #(sandbox.Returned(names), _) =
    roles.list("/config/roles") |> sandbox.run(sandbox.sandbox())
  assert names == Ok([])
}

pub fn only_named_role_files_in_the_user_directory_are_selectable_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs, None)
  let sandbox =
    list.fold(
      ["user.eyg", ".hidden.eyg", "other.json"],
      sandbox,
      fn(sandbox, file) {
        sandbox.with_file(sandbox, path.join(directory, file), "{")
      },
    )
  let assert #(sandbox.Returned(names), _) =
    roles.list(directory) |> sandbox.run(sandbox)
  assert names == Ok(["broken", "reader"])
  let load = fn(name) {
    let assert #(sandbox.Returned(loaded), _) =
      roles.load(directory, name, helpers.state()) |> sandbox.run(sandbox)
    loaded
  }
  assert load("user") == Ok(None)
  let assert Error(_) = load("../reader")
  let assert Error(_) = load("broken")
  let assert Ok(Some(reader)) = load("reader")
  assert reader.name == "reader"
  assert reader.colour == role.Green
}

pub fn a_role_cannot_use_the_opening_directory_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs, None)
  let sandbox =
    sandbox.with_file(
      sandbox,
      path.join(directory, "dynamic.eyg"),
      "let _ = perform CWD({})
     let p = import \"./shared/policy.eyg\"
     {colour: Blue({}), policy: p.deny_all}",
    )
  let assert #(sandbox.Returned(Error(error)), _) =
    roles.load(directory, "dynamic", helpers.state()) |> sandbox.run(sandbox)
  assert string.contains(error, "CWD")
}
