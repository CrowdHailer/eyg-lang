import eyg/cli/helpers
import eyg/cli/internal/roles
import eyg/interpreter/evaluation
import eyg/interpreter/value
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/sandbox
import loam/system
import plinthx/node/path
import simplifile
import touch_grass/policy
import touch_grass/role
import touch_grass/source

pub fn a_missing_role_directory_is_empty_test() {
  use dirs <- helpers.with_config_dir
  assert roles.list(system.Local, dirs) == Ok([])
}

pub fn only_named_role_files_in_the_user_directory_are_selectable_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs)
  list.each(["user.eyg", ".hidden.eyg", "other.json"], fn(file) {
    let assert Ok(_) = simplifile.write(path.join(directory, file), "{")
    Nil
  })
  assert roles.list(system.Local, dirs) == Ok(["broken", "reader"])
  let load = roles.load(system.Local, dirs, _, helpers.state())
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
    roles.load(system.Local, dirs, "dynamic", helpers.state())
    |> sandbox.run(sandbox)
  assert string.contains(error, "CWD")
}

pub fn policy_initializers_capture_the_environment_at_role_selection_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs)
  let sandbox =
    sandbox
    |> sandbox.with_file(
      path.join(directory, "shared/init.eyg"),
      "(_) -> {
         let p = import \"./policy.eyg\"
         let key = perform Env(\"KEY\")
         {env: (_) -> { Mock(key) }, ..p.deny_all}
       }",
    )
    |> helpers.with_role(
      path.join(directory, "client.eyg"),
      "{colour: Blue({}), policy: import \"shared/init.eyg\"}",
    )
  let assert #(sandbox.Returned(Ok(Some(client))), _) =
    roles.load(system.Local, dirs, "client", helpers.state())
    |> sandbox.run(sandbox.with_env(sandbox, "KEY", "first"))
  assert client.colour == role.Blue
  let assert #(sandbox.Returned(Ok(Some(direct))), _) =
    roles.load_policy("shared/init.eyg", directory, helpers.state())
    |> sandbox.run(sandbox.with_env(sandbox, "KEY", "second"))
  assert direct.name == "shared/init.eyg"
  let meta = source.Location(source.Inline, source.Json)
  let decide = policy.decide(_, "Env", value.String("anything"), meta)
  assert decide(client.policy)
    == evaluation.Done(policy.Resume(value.some(value.String("first"))))
  assert decide(direct.policy)
    == evaluation.Done(policy.Resume(value.some(value.String("second"))))
}

pub fn only_initializers_may_read_env_and_gates_must_still_be_pure_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs)
  use invalid <- list.each([
    "let _ = perform Env(\"KEY\") p.deny_all",
    "(_) -> { let _ = perform StandardOut(\"ignored\") p.deny_all }",
    "(_) -> { let _ = perform Env(42) p.deny_all }",
    "(_) -> { let _ = perform Env(\"KEY\") {} }",
    "(_) -> { {env: (k) -> { Mock(perform Env(k)) }, ..p.deny_all} }",
    "{env: (_) -> { Mock(1) }, ..p.deny_all}",
  ])
  let code =
    "let p = import \"./shared/policy.eyg\"\nlet test = " <> invalid <> "\ntest"
  let sandbox =
    sandbox.with_file(sandbox, path.join(directory, "bad.eyg"), code)
  let assert #(sandbox.Returned(Error(reason)), after) =
    roles.load_policy("bad.eyg", directory, helpers.state())
    |> sandbox.run(sandbox)
  assert string.contains(reason, "missing row")
    || string.contains(reason, "type mismatch")
  assert after.stdout == []
}
