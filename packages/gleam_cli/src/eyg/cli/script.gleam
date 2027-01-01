import eyg/interpreter/cast
import eyg/interpreter/state
import eyg/ir/tree as ir
import eyg/sdk/runtime
import gleam/list
import gleam/option.{None, Some}
import loam/execute
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(
  input: source.Input,
  arguments: List(String),
  context: runtime.Context,
  state: execute.State,
) -> system.Effect(Result(Int, String)) {
  use loaded <- system.then(source_io.load_from(input, context.cwd))
  use source <- system.try(loaded)

  // The synthetic `.script(arguments)` wrapper carries the user source's
  // location so any error here is rendered against the actual source.
  let user_meta = source.1
  let arguments =
    list.map(arguments, fn(arg) { #(ir.String(arg), user_meta) })
    |> wrap_list(user_meta)
  let source = #(
    ir.Apply(
      #(ir.Apply(#(ir.Select("script"), user_meta), source), user_meta),
      arguments,
    ),
    user_meta,
  )

  use #(result, _) <- system.map(runtime.block(source, [], context, state))
  case result {
    Ok(#(Some(exit_code), _)) ->
      case cast.as_integer(exit_code) {
        Ok(exit_code) -> Ok(exit_code)
        Error(reason) ->
          Error(execute.render_error(
            reason,
            user_meta,
            state.Empty,
            context.cwd,
          ))
      }
    Ok(#(None, _)) -> Ok(0)
    Error(#(reason, location, _, k)) -> {
      Error(execute.render_error(reason, location, k, context.cwd))
    }
  }
}

fn wrap_list(items, meta) {
  list.fold_right(items, #(ir.Tail, meta), fn(acc, item) {
    #(ir.Apply(#(ir.Apply(#(ir.Cons, meta), item), meta), acc), meta)
  })
}
