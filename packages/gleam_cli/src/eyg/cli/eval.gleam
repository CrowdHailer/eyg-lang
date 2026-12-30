import eyg/cli/internal/config
import eyg/hub/cache
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import loam/execute
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(
  input: source.Input,
  config: config.Config,
) -> system.Effect(Result(Int, String)) {
  use loaded <- system.then(source_io.load(input))
  use #(source, cwd) <- system.try(loaded)

  let state = execute.State(config.client.origin, cache.empty())
  use #(result, _) <- system.then(execute.pure_loop(
    expression.execute(source, []),
    state,
  ))
  case result {
    Ok(value) -> {
      use Nil <- system.map(system.stdout(simple_debug.inspect(value)))
      Ok(0)
    }
    Error(#(reason, location, _env, k)) ->
      system.Done(Error(execute.render_error(reason, location, k, cwd)))
  }
}
