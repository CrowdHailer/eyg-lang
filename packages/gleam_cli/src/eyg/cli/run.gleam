import eyg/sdk/runtime
import loam/execute
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(
  input: source.Input,
  context: runtime.Context,
  state: execute.State,
) -> system.Effect(Result(Int, String)) {
  use loaded <- system.then(source_io.load_from(input, context.cwd))
  use source <- system.try(loaded)

  use #(result, _) <- system.map(runtime.block(source, [], context, state))
  case result {
    Ok(_) -> Ok(0)
    Error(#(reason, location, _, k)) -> {
      Error(execute.render_error(reason, location, k, context.cwd))
    }
  }
}
