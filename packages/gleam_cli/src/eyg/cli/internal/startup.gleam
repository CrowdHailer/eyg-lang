//// Prepare the context to run programs in from the options given to the CLI.

import eyg/cli/args
import eyg/cli/internal/roles
import eyg/cli/runtime
import gleam/dict
import gleam/option.{None, Some}
import gleam/result
import loam/execute
import loam/os
import loam/system
import loam/workspace
import plinthx/node/path
import plinthx/node/util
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
          use env <- system.map(read_env(options.env_file))
          use env <- result.map(env)
          Some(workspace.Workspace(..workspace, env:))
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
