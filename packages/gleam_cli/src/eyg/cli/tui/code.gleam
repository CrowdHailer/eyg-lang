//// Run the agent's code in the TUI.
//// Each line the code writes is given to the TUI as it is written, to show in the chat,
//// the tool result is the value the code returns.
//// The code has no standard input and ends when it exits, rather than the TUI.

import eyg/cli/overlay
import eyg/cli/tui/policies
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/value as v
import gleam/int
import gleam/option.{None, Some}
import loam/execute
import loam/platform/computer
import loam/system
import overlay/agent
import touch_grass/harness/computer as harness
import touch_grass/source
import touch_grass/standard_in

pub type Step {
  /// The code wrote a line to standard out or standard error, `next` runs the rest of it.
  Wrote(text: String, next: system.Effect(Step))
  /// The text of the value the code returned, or why it failed.
  Returned(result: Result(String, String), state: execute.State)
}

pub fn run_with_policy(
  session: overlay.Session(harness.Effect),
  code: String,
  state: execute.State,
  restricted: Bool,
) -> system.Effect(Step) {
  use started <- system.then(overlay.start(session, code, state))
  case started {
    Ok(work) -> perform(work, session, state, restricted)
    Error(reason) -> system.Done(Returned(Error(reason), state))
  }
}

fn perform(
  return: evaluation.Evaluation(Result(_, execute.Debug), _, source.Location),
  session: overlay.Session(_),
  state: execute.State,
  restricted: Bool,
) -> system.Effect(Step) {
  case return {
    evaluation.Done(Ok(#(Some(value), _))) ->
      system.Done(Returned(Ok(agent.inspect_result(value)), state))
    evaluation.Done(Ok(#(None, _))) -> system.Done(Returned(Ok(""), state))
    evaluation.Done(Error(#(reason, location, _env, k))) -> {
      let reason = execute.render_error(reason, location, k, session.cwd)
      system.Done(Returned(Error(reason), state))
    }
    evaluation.Conclude(#(reason, meta, env, k), resume) -> {
      let continue = fn(value, state) {
        evaluation.await(expression.resume(value, env, k))
        |> evaluation.then(resume)
        |> perform(session, state, restricted)
      }
      let fail = fn(reason, state) {
        perform(
          resume(Error(#(reason, meta, env, k))),
          session,
          state,
          restricted,
        )
      }
      case reason {
        break.UnhandledEffect(label, lift) ->
          case computer.cast(label, lift) {
            Ok(harness.StandardOut(text)) | Ok(harness.StandardError(text)) -> {
              // The rest of the code runs once the line has been shown.
              let next =
                system.wait(0)
                |> system.then(fn(_) { continue(v.unit(), state) })
              system.Done(Wrote(text, next))
            }
            Ok(harness.StandardIn) ->
              standard_in.encode(Error("There is no standard input"))
              |> continue(state)
            Ok(harness.Exit(status)) -> {
              let reason = "Exited with status " <> int.to_string(status)
              system.Done(Returned(Error(reason), state))
            }
            Ok(effect) -> {
              case restricted && !policies.allowed(session.cwd, effect) {
                True ->
                  system.Done(Returned(Error("Path denied by policy"), state))
                False -> {
                  use value <- system.then(computer.extrinsic(
                    effect,
                    meta.origin,
                  ))
                  continue(value, state)
                }
              }
            }
            Error(reason) -> fail(reason, state)
          }
        break.UndefinedReference(reference) -> {
          use #(result, state) <- system.then(execute.lookup(
            reference,
            meta.origin,
            state,
          ))
          case result {
            Ok(value) -> continue(value, state)
            Error(reason) -> fail(reason, state)
          }
        }
        _ -> fail(reason, state)
      }
    }
  }
}
