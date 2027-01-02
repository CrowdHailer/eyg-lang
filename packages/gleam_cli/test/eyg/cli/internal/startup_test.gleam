import eyg/cli/args
import eyg/cli/helpers
import eyg/cli/internal/roles
import eyg/cli/internal/startup
import eyg/cli/runtime
import eyg/interpreter/simple_debug
import gleam/javascript/promise
import gleam/option.{None, Some}
import gleam/string
import loam/os
import loam/sandbox
import loam/system
import simplifile
import touch_grass/source

const dirs =
  os.Directories(
    config_dir: "/home/.config",
    cache_dir: "/home/.cache",
    data_dir: "/home/.local",
  )

const project =
  args.Options(place: args.Workspace("project"), env_file: None, role: None)

fn computer() {
  let assert Ok(policy) =
    simplifile.read("../../eyg_packages/overlay/policy.eyg")
  let reader =
    "{colour: Green({}), policy: (_) -> { import \"../policy.eyg\".read_only([\"/docs\"]) }}"
  sandbox.sandbox()
  |> sandbox.with_cwd("/home")
  |> sandbox.with_env("TOKEN", "secret")
  |> sandbox.with_env("OTHER", "secret")
  |> sandbox.with_env("API_KEY", "secret")
  |> sandbox.with_files([
    #("/home/.config/eyg/policy.eyg", policy),
    #("/home/.config/eyg/roles/personal.eyg", reader),
    #(
      "/home/.config/eyg/workspace/home/granted.json",
      "{\"env\": [\"TOKEN\", \"UNSET\"],
        \"secrets\": {\"API_KEY\": [\"api.test\"]},
        \"local\": [\"localhost:3000\"]}",
    ),
    #("/home/.config/eyg/workspace/home/invalid.json", "{\"env\": \"TOKEN\"}"),
    #("/home/granted/env", "TOKEN=test"),
    #("/home/granted/nested/file", ""),
    #("/home/invalid/file", ""),
    #("/home/secret", "host"),
    #("/home/project/docs/guide", "guide"),
    #("/home/project/notes", "notes"),
    #(
      "/home/project/reader.eyg",
      "(_) -> { import \"/.eyg/policy.eyg\".read_only([\"/docs\"]) }",
    ),
    #(
      "/home/project/exclaim.eyg",
      "(_) -> {
        let {deny_all} = import \"/.eyg/policy.eyg\"
        let env = match perform Env(\"API_KEY\") {
          Some(key) -> { Some(!string_append(key, \"!\")) }
          None(_) -> { None({}) }
        }
        {env: (_) -> { Mock(env) }, ..deny_all}
      }",
    ),
    #("/home/project/.eyg/policy.eyg", policy),
    #("/home/project/.eyg/roles/reader.eyg", reader),
    #("/home/project/.eyg/env/dev", "# example\nAPI_KEY=\"a b\"\n"),
  ])
}

fn start(options) {
  let assert #(sandbox.Returned(result), _) =
    startup.context(options, dirs, helpers.state()) |> sandbox.run(computer())
  result
}

pub fn the_nearest_workspace_is_used_unless_on_the_host_test() {
  let start = fn(cwd, options) {
    let sandbox = sandbox.with_cwd(computer(), cwd)
    let assert #(sandbox.Returned(result), _) =
      startup.context(options, dirs, helpers.state()) |> sandbox.run(sandbox)
    result
  }
  let assert Ok(runtime.Context(cwd:, workspace: Some(workspace), ..)) =
    start("/home/project/docs", args.user)
  assert #(cwd, workspace.root) == #("/docs", "/home/project")
  let reader = args.Options(..args.user, role: Some(args.Named("reader")))
  let assert Ok(runtime.Context(role: Some(_), workspace: Some(_), ..)) =
    start("/home/project", reader)

  let host = args.Options(..args.user, place: args.Host)
  let assert Ok(runtime.Context(cwd:, workspace: None, ..)) =
    start("/home/project/docs", host)
  assert cwd == "/home/project/docs"
  let assert Ok(runtime.Context(workspace: None, ..)) =
    start("/home", args.user)
  let env_file = args.Options(..args.user, env_file: Some("granted/env"))
  let assert Error("an env file is for a workspace" <> _) =
    start("/home", env_file)
}

fn run(context: runtime.Context, code) {
  let assert Ok(source) = source.parse(code, source.Inline)
  let assert #(sandbox.Returned(#(Ok(#(Some(value), _)), _)), _) =
    runtime.block(source, [], context, helpers.state())
    |> runtime.confine(context.workspace)
    |> sandbox.run(computer())
  simple_debug.inspect(value)
}

fn read(context, path) {
  run(
    context,
    "match perform ReadFile({path: \"" <> path <> "\", offset: 0, limit: 10}) {
      Ok(bytes) -> { !string_from_binary(bytes) }
      Error(reason) -> { Error(reason) }
    }",
  )
}

pub fn the_user_in_a_workspace_can_only_use_the_workspace_test() {
  let assert Ok(context) = start(project)
  assert roles.name(context.role) == "user"
  assert read(context, "/notes") == "Ok(\"notes\")"
  assert read(context, "notes") == "Ok(\"notes\")"
  assert read(context, "/home/secret") == "Error(\"No such file or directory\")"
  let assert "Error(" <> _ = read(context, "../secret")
  assert read(context, "/.eyg/env/dev") == "Error(\"Permission denied\")"
  assert run(context, "perform CWD({})") == "Ok(\"/\")"
  assert run(context, "perform Env(\"TOKEN\")") == "None({})"
}

pub fn an_env_file_is_the_environment_of_a_workspace_test() {
  let file = "project/.eyg/env/dev"
  let assert Ok(context) = start(args.Options(..project, env_file: Some(file)))
  assert run(context, "perform Env(\"API_KEY\")") == "Some(\"a b\")"
  assert run(context, "perform Env(\"TOKEN\")") == "None({})"
  assert read(context, "/.eyg/env/dev") == "Error(\"Permission denied\")"
  let missing = args.Options(..project, env_file: Some("/.eyg/env/dev"))
  let assert Error(reason) = start(missing)
  assert string.contains(reason, "no such file")
}

pub fn the_configuration_grants_a_workspace_variables_from_the_host_test() {
  let options = args.Options(..project, place: args.Workspace("granted"))
  let assert Ok(context) = start(options)
  assert run(context, "perform Env(\"TOKEN\")") == "Some(\"secret\")"
  assert run(context, "perform Env(\"OTHER\")") == "None({})"
  assert run(context, "perform Env(\"UNSET\")") == "None({})"
  // The env file is chosen for this session so replaces the value from the host.
  let file = Some("granted/env")
  let assert Ok(context) = start(args.Options(..options, env_file: file))
  assert run(context, "perform Env(\"TOKEN\")") == "Some(\"test\")"

  // A grant is only for that directory and not ones in it.
  let nested = args.Options(..project, place: args.Workspace("granted/nested"))
  let assert Ok(context) = start(nested)
  assert run(context, "perform Env(\"TOKEN\")") == "None({})"
  let invalid = args.Options(..project, place: args.Workspace("invalid"))
  let assert Error("invalid workspace grants: " <> _) = start(invalid)
}

pub fn a_secret_is_masked_for_every_role_test() {
  let options = args.Options(..project, place: args.Workspace("granted"))
  let key = "perform Env(\"API_KEY\")"
  let assert Ok(context) = start(options)
  assert run(context, key) == "Some(\"<API_KEY>\")"
  let file = Some("project/.eyg/env/dev")
  let assert Ok(context) = start(args.Options(..options, env_file: file))
  assert run(context, key) == "Some(\"<API_KEY>\")"
}

pub fn the_configuration_grants_a_workspace_local_hosts_test() {
  let local = fn(options) {
    let assert Ok(runtime.Context(workspace: Some(workspace), ..)) =
      start(options)
    workspace.local
  }
  assert local(args.Options(..project, place: args.Workspace("granted")))
    == ["localhost:3000"]
  assert local(project) == []
}

pub fn an_env_file_cannot_be_a_link_test() {
  let assert Ok(cwd) = simplifile.current_directory()
  let directory = cwd <> "/build/env-link"
  let _ = simplifile.delete(directory)
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let assert Ok(_) = simplifile.write(directory <> "/credentials", "KEY=1")
  let assert Ok(_) =
    simplifile.create_symlink(to: "credentials", from: directory <> "/dev")
  let open = fn(file) {
    args.Options(
      ..project,
      place: args.Workspace(directory),
      env_file: Some(file),
    )
    |> startup.context(dirs, helpers.state())
    |> system.run
  }
  use opened <- promise.await(open("build/env-link/credentials"))
  let assert Ok(_) = opened
  use opened <- promise.map(open("build/env-link/dev"))
  let assert Error("the path of the env file cannot contain a link" <> _) =
    opened
}

pub fn without_a_workspace_the_computer_is_used_test() {
  let assert Ok(context) = start(args.user)
  assert read(context, "/home/secret") == "Ok(\"host\")"
  assert run(context, "perform Env(\"TOKEN\")") == "Some(\"secret\")"
}

pub fn a_workspace_has_its_own_roles_test() {
  let reader = args.Options(..project, role: Some(args.Named("reader")))
  let assert Ok(context) = start(reader)
  assert roles.name(context.role) == "reader"
  assert read(context, "/docs/guide") == "Ok(\"guide\")"
  let assert "Error(\"read_file denied by policy" <> _ = read(context, "/notes")

  let personal = args.Named("personal")
  let assert Error(_) = start(args.Options(..project, role: Some(personal)))
  let assert Ok(_) = start(args.Options(..args.user, role: Some(personal)))
}

pub fn a_policy_file_is_found_in_the_workspace_test() {
  let policy = fn(path) {
    start(args.Options(..project, role: Some(args.PolicyFile(path))))
  }
  let assert Ok(context) = policy("reader.eyg")
  assert read(context, "/docs/guide") == "Ok(\"guide\")"
  let assert "Error(\"read_file denied by policy" <> _ = read(context, "/notes")
  let assert Error(_) = policy("project/reader.eyg")
  let assert Error(_) = policy("/home/.config/eyg/policy.eyg")
}

pub fn a_policy_reads_the_environment_when_it_is_started_test() {
  let options =
    args.Options(..project, role: Some(args.PolicyFile("exclaim.eyg")))
  let file = Some("project/.eyg/env/dev")
  let assert Ok(context) = start(args.Options(..options, env_file: file))
  assert run(context, "perform Env(\"API_KEY\")") == "Some(\"a b!\")"
  let assert Ok(context) = start(options)
  assert run(context, "perform Env(\"API_KEY\")") == "None({})"
}

pub fn a_workspace_cannot_contain_the_configuration_test() {
  let open = fn(path) {
    start(args.Options(..project, place: args.Workspace(path)))
  }
  let assert Error(reason) = open("/home")
  assert string.contains(reason, "contains your EYG configuration")
  assert string.contains(reason, "--host")
  let assert Error(_) = open("/home/.config/eyg")
  let assert Error(_) = open("/")
  let assert Error(_) = open("/missing")
}
