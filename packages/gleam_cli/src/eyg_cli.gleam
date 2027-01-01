import argv
import eyg/cli/args
import eyg/cli/check
import eyg/cli/compile
import eyg/cli/eval
import eyg/cli/fetch
import eyg/cli/internal/config
import eyg/cli/internal/roles
import eyg/cli/parse
import eyg/cli/publish
import eyg/cli/rpc
import eyg/cli/run
import eyg/cli/script
import eyg/cli/share
import eyg/cli/shell
import eyg/cli/signatory
import eyg/cli/tui
import eyg/cli/version
import eyg/hub/cache
import eyg/sdk/runtime
import gleam/javascript/promise
import gleam/javascript/promisex
import gleam/result
import loam/execute
import loam/system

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

fn execute(parsed: args.Args) -> promise.Promise(Result(Int, String)) {
  case parsed {
    args.Help -> help() |> system.run()
    args.Version -> version() |> system.run()
    args.InvalidArguments(message) ->
      system.Done(Error(message)) |> system.run()

    _ -> with_config(parsed)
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

fn with_config(parsed: args.Args) -> promise.Promise(Result(Int, String)) {
  use config <- promise.await(config.load() |> system.run())
  use config <- promisex.try_sync(
    config |> result.replace_error("failed to load config"),
  )
  case parsed {
    args.Help | args.Version | args.InvalidArguments(_) ->
      panic as "handled above"
    args.Shell(input, role) -> {
      use context, state <- with_runtime(config, role, cache.empty())
      shell.execute(input, context, state) |> system.run()
    }
    args.Tui(screen, input, role) -> {
      use context, state <- with_runtime(config, role, cache.ready())
      tui.execute(screen, input, context, state, config.dirs)
    }
    args.Run(input:, role:) -> {
      use context, state <- with_runtime(config, role, cache.empty())
      run.execute(input, context, state) |> system.run()
    }
    args.Rpc(role:) -> {
      use context, state <- with_runtime(config, role, cache.empty())
      rpc.execute(context, state)
    }
    args.Script(input:, arguments:, role:) -> {
      use context, state <- with_runtime(config, role, cache.empty())
      script.execute(input, arguments, context, state) |> system.run()
    }
    args.Eval(input:) -> eval.execute(input, config) |> system.run()
    args.Check(input:) -> check.execute(input, config) |> system.run()
    args.Compile(input:) -> compile.execute(input, config) |> system.run()
    args.Parse(input:) -> parse.execute(input, config) |> system.run()
    args.Share(input:) -> share.execute(input, config) |> system.run()
    args.Fetch(cid:) -> fetch.execute(cid, config) |> system.run()
    args.Publish(package:, file:) ->
      publish.execute(package, file, config) |> system.run()
    args.SignatoryInitial(name:) ->
      signatory.initial(name, config) |> system.run()
    args.SignatoryList -> signatory.list(config) |> system.run()
    args.SignatoryShow(alias:) -> signatory.show(alias, config) |> system.run()
  }
}

fn with_runtime(config: config.Config, selection, cache, run) {
  use cwd <- promise.try_await(system.run(system.cwd()))
  let state = execute.State(config.client.origin, cache)
  let load = case selection {
    args.Named(name) -> roles.load(roles.directory(config.dirs), name, state)
    args.PolicyFile(path) -> roles.load_policy(path, cwd, state)
  }
  use role <- promise.try_await(system.run(load))
  run(runtime.Context(cwd, role), state)
}
