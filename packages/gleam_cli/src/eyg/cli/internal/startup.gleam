//// Prepare the context to run programs in from the options given to the CLI.

import eyg/cli/args
import eyg/cli/internal/roles
import eyg/cli/runtime
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import loam/execute
import loam/os
import loam/system
import loam/workspace
import plinthx/node/path
import plinthx/node/util
import simplifile
import touch_grass/file_system

pub fn context(
  options: args.Options,
  dirs: os.Directories,
  state: execute.State,
) -> system.Effect(Result(runtime.Context, String)) {
  use workspace <- system.then(open_workspace(options, dirs))
  use workspace <- system.try(workspace)
  let context = {
    use cwd <- system.then(system.cwd())
    use cwd <- system.try(cwd)
    use role <- system.map(case options.role {
      None -> system.Done(Ok(None))
      Some(args.Named(name)) ->
        roles.directory(dirs, workspace) |> roles.load(name, state)
      Some(args.PolicyFile(path)) -> roles.load_policy(path, cwd, state)
    })
    use role <- result.map(role)
    runtime.Context(cwd:, role:, workspace:)
  }
  // The policy of a role is from the workspace, it is not trusted to load files outside it.
  runtime.confine(context, workspace)
}

fn open_workspace(options: args.Options, dirs: os.Directories) {
  use found <- system.then(case options.place {
    args.Nearest -> workspace.find()
    args.Workspace(path) ->
      system.map(workspace.open(path), result.map(_, Some))
    args.Host -> system.Done(Ok(None))
  })
  use found <- system.try(found)
  case found, options.env_file {
    None, Some(_) ->
      system.Done(Error("an env file is for a workspace, use --workspace"))
    None, None -> system.Done(Ok(None))
    Some(workspace), _ -> {
      // The configuration holds provider keys.
      let config = path.join(dirs.config_dir, "eyg")
      use config <- system.then(system.real_path(config))
      case result.map(config, workspace.contains(workspace, _)) {
        Ok(False) -> {
          use grants <- system.then(read_grants(dirs, workspace))
          use #(names, workspace) <- system.try(grants)
          use granted <- system.then(host_env(names))
          use env <- system.map(read_env(options.env_file))
          use env <- result.map(env)
          Some(workspace.Workspace(..workspace, env: dict.merge(granted, env)))
        }
        _ -> {
          let reason =
            workspace.root
            <> " cannot be a workspace, it contains your EYG configuration. Use --host to start without a workspace"
          system.Done(Error(reason))
        }
      }
    }
  }
}

/// The host variables, secrets and local hosts that the user lets a workspace use.
/// They are listed in the user's configuration, where the project cannot change them.
fn read_grants(dirs: os.Directories, workspace: workspace.Workspace) {
  let file =
    path.join(dirs.config_dir, "eyg/workspace" <> workspace.root <> ".json")
  use info <- system.then(system.file_info(file))
  use contents <- system.map(case info {
    Error(simplifile.Enoent) -> system.Done(Ok("{}"))
    _ -> system.read_file(file)
  })
  use contents <- result.try(contents)
  json.parse(contents, {
    let names = decode.list(decode.string)
    let hosts = decode.dict(decode.string, names)
    use env <- decode.optional_field("env", [], names)
    use secrets <- decode.optional_field("secrets", dict.new(), hosts)
    use local <- decode.optional_field("local", [], names)
    let env = list.append(env, dict.keys(secrets))
    let workspace = workspace.Workspace(..workspace, secrets:, local:)
    decode.success(#(env, workspace))
  })
  |> result.replace_error("invalid workspace grants: " <> file)
}

fn host_env(names) {
  use env, name <- system.fold(names, dict.new())
  use value <- system.map(system.env(name))
  case value {
    Some(value) -> dict.insert(env, name, value)
    None -> env
  }
}

fn read_env(file) {
  case file {
    None -> system.Done(Ok(dict.new()))
    Some(file) -> {
      use cwd <- system.then(system.cwd())
      use cwd <- system.try(cwd)
      use real <- system.then(system.real_path(file))
      use contents <- system.map(system.read_file(file))
      // A project can contain a link to one of your files where its env file should be.
      case real, file_system.resolve_path(Some(cwd), file) {
        Ok(real), Ok(path) if real == path ->
          result.map(contents, fn(text) { dict.from_list(util.parse_env(text)) })
        _, _ ->
          Error("the path of the env file cannot contain a link: " <> file)
      }
    }
  }
}
