//// Decide if a program has the expected outcome.

import eyg/evals/workspace.{type Ready, type Workspace}
import eyg/ir/tree as ir
import eyg/sdk
import gleam/int
import gleam/result
import gleam/string
import overlay/agent

pub type Verdict {
  Passed
  /// The program ran and returned something else.
  Wrong(got: String)
  /// The right value was written in the program instead of being computed.
  Hardcoded
  /// The program returns the right value but the type checker does not accept it.
  Unchecked(message: String)
  /// No value was returned.
  Failed(failure: sdk.Failure)
  /// The model did not call the run tool, or had no completions left.
  NoProgram(reason: String)
  /// The provider failed, this says nothing about the model.
  Unavailable(reason: String)
}

/// Run a program in the task's workspace and grade it.
pub fn program(ready: Ready, code: String) -> Verdict {
  let #(result, after) = workspace.run(ready.workspace, code)
  case result {
    Error(sdk.Failure(sdk.Type, message)) ->
      case workspace.run_unchecked(ready.workspace, code) {
        #(Ok(value), after) ->
          case workspace.outcome(ready, after, value) {
            Ok(value) if value == ready.expected -> Unchecked(message)
            _ -> Failed(sdk.Failure(sdk.Type, message))
          }
        _ -> Failed(sdk.Failure(sdk.Type, message))
      }
    _ -> outcome(ready, after, code, result)
  }
}

/// Grade the value of a program that was already run.
pub fn outcome(
  ready: Ready,
  after: Workspace,
  code: String,
  result: Result(sdk.Value, sdk.Failure),
) -> Verdict {
  case result.try(result, workspace.outcome(ready, after, _)) {
    Error(failure) -> Failed(failure)
    Ok(value) ->
      case value == ready.expected, computes(code) {
        True, True -> Passed
        True, False -> Hardcoded
        False, _ -> Wrong(shorten(agent.inspect_result(value), 600))
      }
  }
}

/// A program that only builds data has worked nothing out.
fn computes(code) {
  case sdk.parse(code) {
    Ok(program) -> has_work(program)
    Error(_) -> False
  }
}

fn has_work(node: ir.Node(_)) {
  case node.0 {
    ir.Lambda(..) | ir.Builtin(..) | ir.Perform(..) | ir.Reference(..) -> True
    ir.Apply(func, argument) -> has_work(func) || has_work(argument)
    ir.Let(definition:, body:, ..) -> has_work(definition) || has_work(body)
    _ -> False
  }
}

pub fn shorten(text, limit) {
  case string.length(text) {
    length if length <= limit -> text
    length ->
      string.slice(text, 0, limit)
      <> "… "
      <> int.to_string(length - limit)
      <> " more characters"
  }
}

pub fn label(verdict) -> String {
  case verdict {
    Passed -> "passed"
    Wrong(..) -> "wrong"
    Hardcoded -> "hardcoded"
    Unchecked(..) -> "unchecked"
    Failed(sdk.Failure(sdk.Syntax, _)) -> "syntax"
    Failed(sdk.Failure(sdk.Type, _)) -> "type"
    Failed(sdk.Failure(sdk.Runtime, _)) -> "runtime"
    Failed(sdk.Failure(sdk.OutOfFuel, _)) -> "out of fuel"
    NoProgram(..) -> "no program"
    Unavailable(..) -> "unavailable"
  }
}

pub fn detail(verdict) -> String {
  case verdict {
    Passed | Hardcoded -> ""
    Wrong(got:) -> got
    Unchecked(message:) -> message
    Failed(failure) -> failure.message
    NoProgram(reason:) | Unavailable(reason:) -> reason
  }
}
