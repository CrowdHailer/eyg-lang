import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/debug as type_debug
import eyg/analysis/type_/isomorphic as t
import eyg/cli/runtime
import eyg/interpreter/break
import eyg/interpreter/simple_debug
import eyg/ir/tree
import eyg/parser
import eyg/parser/parser.{UnexpectEnd} as _
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/check
import loam/execute
import loam/ir
import loam/source as source_io
import loam/system
import touch_grass/source

pub fn execute(input, context: runtime.Context, state: execute.State) {
  use initial <- system.then(read_input(input, context, state))
  use #(scope, state) <- system.try(initial)
  use Nil <- system.then(system.stdout("type /help for shell commands"))
  loop("", scope, [], context, state)
}

pub fn read_input(input, context: runtime.Context, state: execute.State) {
  case input {
    Some(input) -> {
      use loaded <- system.then(source_io.load_from(input, context.cwd))
      use source <- system.try(loaded)
      let source = ir.apply(ir.apply(ir.select("shell"), source), ir.unit())
      let run = runtime.block(source, [], context, state)
      use #(result, state) <- system.map(run)
      case result {
        Ok(#(_, scope)) -> Ok(#(scope, state))
        Error(#(break.UnhandledEffect("Break", _), _, env, _)) ->
          Ok(#(env.scope, state))
        Error(#(reason, location, _, k)) -> {
          Error(execute.render_error(reason, location, k, context.cwd))
        }
      }
    }
    None -> system.Done(Ok(#([], state)))
  }
}

// `defs` is the assignments entered so far, kept so `/type` can type
// check an expression against the variables in scope. The runtime
// `scope` holds values, not types, so type checking re-runs inference
// over the accumulated definitions.
fn loop(
  buffer,
  scope,
  defs,
  context: runtime.Context,
  state: execute.State,
) -> system.Effect(_) {
  use input <- system.then(system.prompt("> "))
  case input {
    Ok("") -> system.Done(Ok(0))
    Ok(code) -> {
      let code = case buffer {
        "" -> code
        _ -> buffer <> "\n" <> code
      }
      use #(output, #(buffer, scope, defs, state)) <- system.then(handle(
        code,
        scope,
        defs,
        context,
        state,
      ))

      use _ <- system.then(
        system.traverse(output, fn(line) {
          case line {
            Ok(line) -> system.stdout(line)
            Error(line) -> system.write_stderr(line <> "\n")
          }
        }),
      )
      loop(buffer, scope, defs, context, state)
    }
    Error(Nil) -> system.Done(Error("failed input."))
  }
}

pub fn handle(code, scope, defs, context: runtime.Context, state) {
  case code {
    "/" <> command -> handle_meta(command, scope, defs, context, state)
    _ -> {
      case parser.block_from_string(code) {
        Ok(#(#(assignments, tail), _)) -> {
          let tail = option.unwrap(tail, #(tree.Vacant, #(0, 0)))
          let source =
            list.fold_right(assignments, tail, fn(acc, assignment) {
              let #(label, value, at) = assignment
              #(tree.Let(label, value, acc), at)
            })
          let located =
            tree.map_annotation(source, fn(span) {
              source.Location(source.Inline, source.Text(code, span))
            })
          use #(result, state) <- system.map(runtime.block(
            located,
            scope,
            context,
            state,
          ))
          case result {
            Ok(#(Some(value), scope)) -> #(
              [Ok(simple_debug.inspect(value))],
              #("", scope, list.append(defs, assignments), state),
            )
            Ok(#(None, scope)) -> #(
              [],
              #("", scope, list.append(defs, assignments), state),
            )
            Error(#(reason, location, _env, k)) -> #(
              [
                Error(execute.render_error(reason, location, k, context.cwd)),
              ],
              #("", scope, defs, state),
            )
          }
        }
        Error(UnexpectEnd) -> system.Done(#([], #(code, scope, defs, state)))
        Error(reason) ->
          system.Done(#(
            [Error(parser.format_error(reason, code))],
            #("", scope, defs, state),
          ))
      }
    }
  }
}

fn handle_meta(command, scope, defs, context, state) {
  let #(name, argument) = case string.split_once(command, " ") {
    Ok(#(name, argument)) -> #(name, argument)
    Error(Nil) -> #(string.trim(command), "")
  }
  use message <- system.map(case name {
    "help" -> system.Done(help_text)
    "scope" -> system.Done(render_scope(scope))
    "type" | "t" -> type_of(argument, defs, context, state)
    "" -> system.Done("missing command, try /help")
    _ -> system.Done("unknown command /" <> name <> ", try /help")
  })
  #([Ok(message)], #("", scope, defs, state))
}

pub const help_text =
  "shell commands:
  /help            show this message
  /scope           list the variables in scope
  /type <expr>     infer and show the type of an expression
  /t <expr>        alias for /type
an empty line exits the shell"

/// Render the variables in scope, oldest binding first. A name rebound by
/// a later `let` is shown once, at its most recent value.
pub fn render_scope(scope) -> String {
  let #(_, lines) =
    list.fold(scope, #([], []), fn(acc, entry) {
      let #(seen, lines) = acc
      let #(name, value) = entry
      case list.contains(seen, name) {
        True -> acc
        False -> #([name, ..seen], [
          name <> " = " <> simple_debug.inspect(value),
          ..lines
        ])
      }
    })
  case lines {
    [] -> "(no variables in scope)"
    _ -> string.join(lines, "\n")
  }
}

/// Infer and render the type of `argument`. It is type checked wrapped in
/// `defs`, the assignments entered earlier in the session, so it can
/// refer to the variables in scope.
pub fn type_of(
  argument: String,
  defs,
  context: runtime.Context,
  state: execute.State,
) -> system.Effect(String) {
  case string.trim(argument) {
    "" -> system.Done("usage: /type <expression>")
    argument ->
      case parser.block_from_string(argument) {
        Error(UnexpectEnd) -> system.Done("incomplete expression")
        Error(reason) -> system.Done(parser.format_error(reason, argument))
        Ok(#(#(assignments, tail), _)) -> {
          let tail = option.unwrap(tail, #(tree.Vacant, #(0, 0)))
          let source =
            list.fold_right(
              list.append(defs, assignments),
              tail,
              fn(acc, assignment) {
                let #(label, value, at) = assignment
                #(tree.Let(label, value, acc), at)
              },
            )
            |> tree.map_annotation(fn(_) {
              source.Location(source.Inline, source.Json)
            })
          let inference = runtime.inference(context)
          let check = check.check_from(source, context.cwd, inference, state)
          use #(_poly, type_, errors, analysis) <- system.map(check)
          case errors {
            [] -> type_debug.render_type(type_) <> effect_summary(analysis)
            [#(_location, reason), ..] ->
              "type error: " <> type_debug.render_reason(reason)
          }
        }
      }
  }
}

// Effects performed by an expression, shown after the value type as
// `! <Effect, ...>`. A pure expression leaves an unbound effect variable,
// which renders as no effects.
fn effect_summary(analysis: infer.Analysis(_)) -> String {
  let #(_node, #(_result, _type, effect, _scope)) = analysis.tree
  case effect_labels(binding.resolve(effect, analysis.bindings)) {
    [] -> ""
    labels -> " ! <" <> string.join(labels, ", ") <> ">"
  }
}

fn effect_labels(effect) -> List(String) {
  case effect {
    t.EffectExtend(label, _, tail) -> [label, ..effect_labels(tail)]
    _ -> []
  }
}
