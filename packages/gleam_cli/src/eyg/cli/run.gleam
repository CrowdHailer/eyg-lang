import eyg/cli/internal/config
import eyg/hub/cache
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
  use #(result, _) <- system.map(execute.block(source, [], state))
  case result {
    Ok(_) -> Ok(0)
    Error(#(reason, location, _, k)) -> {
      Error(execute.render_error(reason, location, k, cwd))
    }
  }
}
