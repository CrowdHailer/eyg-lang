import argv
import eyg/cli/args
import eyg/cli/check
import eyg/cli/compile
import eyg/cli/eval
import eyg/cli/fetch
import eyg/cli/internal/config
import eyg/cli/internal/roles
import eyg/cli/internal/workspace
import eyg/cli/parse
import eyg/cli/publish
import eyg/cli/run
import eyg/cli/runtime
import eyg/cli/script
import eyg/cli/share
import eyg/cli/shell
import eyg/cli/signatory
import eyg/cli/tui
import eyg/cli/tui/app
import eyg/cli/version
import eyg/hub/cache
import gleam/javascript/promise
import gleam/javascript/promisex
import gleam/option.{None, Some}
import gleam/result
import loam/execute
import loam/system
import loam/workspace_fs

pub fn main() -> promise.Promise(Nil) {
  start(argv.load().arguments)
}

/// Run CLI arguments, including output and process exit, through system effects.
pub fn start(arguments: List(String)) -> promise.Promise(Nil) {
  use result <- promise.await(execute(args.parse(arguments)))
  case result {
    Ok(n) -> system.exit(n)
    Error(reason) -> {
      use Nil <- system.then(system.write_stderr(reason <> "\n"))
      system.exit(1)
    }
  }
  |> system.run
}

fn execute(launch: args.Launch) -> promise.Promise(Result(Int, String)) {
  case launch.command {
    args.Help -> help() |> system.run()
    args.Version -> version() |> system.run()
    args.InvalidArguments(message) -> promise.resolve(Error(message))
    command -> {
      use root <- promisex.try_sync(case launch.mode {
        args.Discover -> workspace_fs.discover()
        args.Workspace(directory) ->
          workspace_fs.open(directory) |> result.map(Some)
        args.Escape -> Ok(None)
      })
      case root, command {
        None, _ if launch.env_file != None ->
          promise.resolve(Error("--env-file requires a workspace"))
        None, _ -> {
          use config <- promise.await(config.load() |> system.run())
          use config <- promisex.try_sync(
            config |> result.replace_error("failed to load config"),
          )
          dispatch(command, config, system.Local)
        }
        Some(_), args.Tui(app.Chat, ..)
        | Some(_), args.Publish(..)
        | Some(_), args.SignatoryInitial(_)
        | Some(_), args.SignatoryList
        | Some(_), args.SignatoryShow(_)
        -> promise.resolve(Error("This command is unavailable in a workspace"))
        Some(root), _ -> {
          use host <- promise.try_await(
            system.run(workspace.load(root, launch.env_file)),
          )
          dispatch(command, config.workspace(), host)
        }
      }
    }
  }
}

fn help() {
  use Nil <- system.map(system.stdout(args.help_text))
  Ok(0)
}

fn version() {
  use Nil <- system.map(system.stdout("eyg " <> version.string()))
  Ok(0)
}

fn dispatch(parsed: args.Args, config: config.Config, host) {
  let run_effect = system.run_on(host, _)
  case parsed {
    args.Help | args.Version | args.InvalidArguments(_) ->
      panic as "handled above"
    args.Shell(input, role) -> {
      use context, state <- with_runtime(config, host, role, cache.empty())
      shell.execute(input, context, state) |> run_effect()
    }
    args.Tui(screen, input, role) -> {
      use context, state <- with_runtime(config, host, role, cache.ready())
      tui.execute(screen, input, context, state, config.dirs)
    }
    args.Run(input:, role:) -> {
      use context, state <- with_runtime(config, host, role, cache.empty())
      run.execute(input, context, state) |> run_effect()
    }
    args.Script(input:, arguments:, role:) -> {
      use context, state <- with_runtime(config, host, role, cache.empty())
      script.execute(input, arguments, context, state) |> run_effect()
    }
    args.Eval(input:) -> eval.execute(input, config) |> run_effect()
    args.Check(input:) -> check.execute_on(input, config, host) |> run_effect()
    args.Compile(input:) -> compile.execute(input, config) |> run_effect()
    args.Parse(input:) -> parse.execute(input, config) |> run_effect()
    args.Share(input:) -> share.execute(input, config) |> run_effect()
    args.Fetch(cid:) -> fetch.execute(cid, config) |> run_effect()
    args.Publish(package:, file:) ->
      publish.execute(package, file, config) |> run_effect()
    args.SignatoryInitial(name:) ->
      signatory.initial(name, config) |> run_effect()
    args.SignatoryList -> signatory.list(config) |> run_effect()
    args.SignatoryShow(alias:) -> signatory.show(alias, config) |> run_effect()
  }
}

fn with_runtime(config: config.Config, host, selection, cache, run) {
  use cwd <- promise.try_await(system.run_on(host, system.cwd()))
  let state = execute.State(config.client.origin, cache)
  let load = case selection {
    args.Named(name) -> roles.load(host, config.dirs, name, state)
    args.PolicyFile(path) -> roles.load_policy(path, cwd, state)
  }
  use role <- promise.try_await(system.run_on(host, load))
  run(runtime.Context(cwd, role, host), state)
}
