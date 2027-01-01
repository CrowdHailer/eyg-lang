import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/debug
import eyg/cli/internal/config
import eyg/hub/cache
import eyg/sdk/check
import gleam/list
import loam/execute
import loam/platform/computer
import loam/source as source_io
import loam/system
import touch_grass/interface
import touch_grass/source

pub fn execute(
  input: source.Input,
  config: config.Config,
) -> system.Effect(Result(Int, String)) {
  use loaded <- system.then(source_io.load(input))
  use #(source, cwd) <- system.try(loaded)

  let context =
    infer.pure() |> infer.with_effects(interface.types(computer.effects()))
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
