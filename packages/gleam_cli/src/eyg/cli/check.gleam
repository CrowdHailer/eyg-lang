import eyg/analysis/type_/binding/debug
import eyg/cli/internal/config
import eyg/cli/runtime
import eyg/hub/cache
import gleam/list
import gleam/option.{None}
import loam/check
import loam/execute
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(
  input: source.Input,
  config: config.Config,
) -> system.Effect(Result(Int, String)) {
  execute_on(input, config, system.Local)
}

pub fn execute_on(input, config: config.Config, host) {
  use loaded <- system.then(source_io.load(input))
  use #(source, cwd) <- system.try(loaded)

  let context = runtime.inference(runtime.Context(cwd, None, host))
  let state = execute.State(config.client.origin, cache.empty())

  use #(_poly, type_, errors, _) <- system.then(check.check_from(
    source,
    cwd,
    context,
    state,
  ))

  use Nil <- system.then(
    system.each(
      list.map(errors, fn(error) {
        check.render_error(error) |> system.stdout()
      }),
    ),
  )

  case errors {
    [] -> {
      let type_ = debug.render_type(type_)
      use Nil <- system.then(system.stdout(type_))
      system.Done(Ok(0))
    }
    _ -> {
      Error("")
      |> system.Done
    }
  }
}
