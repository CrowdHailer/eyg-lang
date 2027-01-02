//// Run the agent's code in the TUI.
//// Each line the code writes is given to the TUI as it is written, to show in the chat,
//// the tool result is the value the code returns.
//// The code has no standard input and ends when it exits, rather than the TUI.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/tui/references
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/state as interpreter
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import eyg/sdk/runtime
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/set
import loam/execute
import loam/platform/computer
import loam/system
import overlay/agent
import touch_grass/harness/computer as harness
import touch_grass/source
import touch_grass/standard_in

pub type Step {
  ImportsRead(Check)
  /// The code wrote a line to standard out or standard error, `next` runs the rest of it.
  Wrote(text: String, next: system.Effect(Step))
  /// The text of the value the code returned, or why it failed.
  Returned(result: Result(String, String))
}

/// Only file imports are local to a tool call. Each check uses the latest hub cache.
pub opaque type Check {
  Check(
    node: Result(ir.Node(source.Location), String),
    files: dict.Dict(references.FileKey, references.File),
    previous: set.Set(references.Dependency),
  )
}

pub fn prepare(code: String) {
  Check(source.parse_input(code, source.Stdin), dict.new(), set.new())
}

pub fn run(context: runtime.Context, check: Check, state: execute.State) {
  case check.node {
    Error(reason) -> #(state, None, [system.Done(Returned(Error(reason)))])
    Ok(node) -> {
      let #(analysis, tracked) =
        infer.check(runtime.inference(context), node)
        |> references.check(state.cache, check.files, 0, check.previous, False)
      let state = execute.State(..state, cache: tracked.cache)
      let pending = Check(check.node, tracked.files, tracked.dependencies)
      let waiting =
        list.any(infer.missing_references(analysis), references.loading(
          tracked.files,
          tracked.cache,
          _,
        ))
      case tracked.reads, waiting {
        [_, ..], _ -> #(state, None, [read_imports(tracked.reads, pending)])
        [], True -> #(state, Some(pending), [])
        [], False -> {
          let errors = infer.all_errors(analysis)
          let started =
            runtime.start_checked(node, context, errors, analysis, state)
          let step = case started {
            Ok(work) -> perform(work, context.cwd, state, tracked.values)
            Error(reason) -> system.Done(Returned(Error(reason)))
          }
          #(state, None, [step])
        }
      }
    }
  }
}

fn read_imports(reads, check: Check) {
  let read =
    system.traverse(reads, fn(read) {
      let #(key, _) = read
      use result <- system.map(references.read(key))
      let file = case result {
        Ok(module) -> references.Read(module, False)
        Error(reason) -> references.Unreadable(reason)
      }
      #(key, file)
    })
  use files <- system.map(read)
  let files = dict.merge(check.files, dict.from_list(files))
  ImportsRead(Check(..check, files:))
}

fn perform(
  return: evaluation.Evaluation(Result(_, execute.Debug), _, source.Location),
  cwd: String,
  state: execute.State,
  imports,
) -> system.Effect(Step) {
  case return {
    evaluation.Done(Ok(#(Some(value), _))) ->
      system.Done(Returned(Ok(agent.inspect_result(value))))
    evaluation.Done(Ok(#(None, _))) -> system.Done(Returned(Ok("")))
    evaluation.Done(Error(#(reason, location, _env, k))) -> {
      let reason = execute.render_error(reason, location, k, cwd)
      system.Done(Returned(Error(reason)))
    }
    evaluation.Conclude(#(reason, meta, env, k) as debug, resume) -> {
      let continue = fn(value) {
        evaluation.await(expression.resume(value, env, k))
        |> evaluation.then(resume)
        |> perform(cwd, state, imports)
      }
      let fail = fn(reason) {
        perform(resume(Error(#(reason, meta, env, k))), cwd, state, imports)
      }
      case reason {
        break.UnhandledEffect(label, lift) ->
          case computer.cast(label, lift) {
            Ok(harness.StandardOut(text)) | Ok(harness.StandardError(text)) -> {
              // The rest of the code runs once the line has been shown.
              let next =
                system.wait(0)
                |> system.then(fn(_) { continue(v.unit()) })
              system.Done(Wrote(text, next))
            }
            Ok(harness.StandardIn) ->
              standard_in.encode(Error("There is no standard input"))
              |> continue
            Ok(harness.Exit(status)) -> {
              let reason = "Exited with status " <> int.to_string(status)
              system.Done(Returned(Error(reason)))
            }
            Ok(effect) -> {
              use value <- system.then(computer.extrinsic(effect, meta.origin))
              continue(value)
            }
            Error(reason) -> fail(reason)
          }
        // apply_policy keeps the program's stack in `resume`. A reference
        // with its own stack belongs to a separately checked, pure role gate.
        break.UndefinedReference(_) if k != interpreter.Empty -> {
          let gate =
            evaluation.await(Error(debug))
            |> execute.pure(state, expression.resume)
          use #(result, _) <- system.then(gate)
          perform(resume(result), cwd, state, imports)
        }
        break.UndefinedReference(_) -> {
          let result =
            references.static_loop(
              Error(debug),
              state.cache,
              imports,
              expression.resume,
            )
          perform(resume(result), cwd, state, imports)
        }
        _ -> fail(reason)
      }
    }
  }
}
