//// Prepare the context to run programs in from the options given to the CLI.

import eyg/cli/args
import eyg/cli/internal/roles
import eyg/cli/runtime
import gleam/option.{None, Some}
import gleam/result
import loam/execute
import loam/os
import loam/system
import loam/workspace
import plinthx/node/path

pub fn context(
  options: args.Options,
  dirs: os.Directories,
  state: execute.State,
) -> system.Effect(Result(runtime.Context, String)) {
  use workspace <- system.then(open_workspace(options.place, dirs))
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

fn open_workspace(place, dirs: os.Directories) {
  use found <- system.then(case place {
    args.Nearest -> workspace.find()
    args.Workspace(path) ->
      system.map(workspace.open(path), result.map(_, Some))
    args.Host -> system.Done(Ok(None))
  })
  use found <- system.try(found)
  case found {
    None -> system.Done(Ok(None))
    Some(workspace) -> {
      // The configuration holds provider keys.
      let config = path.join(dirs.config_dir, "eyg")
      use config <- system.map(system.real_path(config))
      case result.map(config, workspace.contains(workspace, _)) {
        Ok(False) -> Ok(Some(workspace))
        _ -> {
          let reason =
            workspace.root
            <> " cannot be a workspace, it contains your EYG configuration. Use --host to start without a workspace"
          Error(reason)
        }
      }
    }
  }
}
