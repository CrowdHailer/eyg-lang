//// The module for dealing with tool calls from an LLM
//// There is more than way to wire up an agent to user input.
//// User input is not the responsibility of this module and it handles the inner loop only.

import eyg/analysis/type_/binding/debug
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import oas/generator/utils
import ogre/origin.{type Origin}
import overlay/llm/chat
import overlay/llm/tool
import overlay/tools/run
import touch_grass/http
import touch_grass/interface

/// Construct the system prompt for an agent
pub fn system_prompt(
  origin: Origin,
  effects: List(interface.Interface(a, b)),
  readme: String,
) -> String {
  let scheme = http.scheme_to_eyg(origin.scheme)
  let host = v.String(origin.host)
  let port = v.option(origin.port, v.Integer)

  "You are an expert automation assistant.
You help users by executing EYG scripts to interact with the users system.
Do not guess language syntax, library functions, effect signatures, or external API contracts.
Consult documentation and probe small examples before building on them.

ALWAYS use djot syntax for your responses.
DO NOT write code blocks in your responses unless explicitly asked.
All code execution uses the 'run' tool.
Every program has the variable context in scope, it is the module described in the Context section at the end of this prompt.
Each run has a fresh local scope, bindings from earlier calls are not retained. 
Returned values and output from StandardOut and StandardError are included in the tool result.
Large tool results are truncated with an explicit marker.
 
To fetch a guide run the following script.
ALWAYS fetch the EYG syntax guide before writing scripts

```eyg
let request = {
  method: GET({}),
  scheme: " <> simple_debug.inspect(scheme) <> ",
  host: " <> simple_debug.inspect(host) <> ",
  port: " <> simple_debug.inspect(port) <> ",
  path: \"/guides/eyg-syntax-guide.md\",
  query: None({}),
  headers: [],
  body: !string_to_binary(\"\")
}
match perform Fetch(request) {
  Ok({body}) -> {
    match !string_from_binary(body) {
      Ok(text) -> { text }
      Error(_) -> { \"Not a utf-8 response.\" }
    }
  }
  Error(reason) -> { !string_append(\"fetch guide \", reason) }
}
```

## Documentation and packages

Full documentation, inclueding an index of guides is available at " <> origin.to_string(
    origin,
  ) <> "/llms.txt.
The index covers libraries, HTTP, JSON, filesystem operations, builtins, and testing.

Published packages are available directly as @name expressions, there is no install step.
Prefer maintained packages to implementing general-purpose utilities locally, especially encoders and parsers for structured formats.
A package is alway pure find the available fields by evaluating simply `@package` and reviewing the tool return.

## Policies and credentials

This environment has the following effects

"
  |> string.append(
    effects
    |> list.map(describe_effect)
    |> string.join("\n"),
  ) <> "

Remember to always use perform to call an effect.

# Context

" <> readme
}

pub fn describe_effect(effect: interface.Interface(a, b)) -> String {
  let interface.Interface(name:, lift_type:, lower_type:, decode: _) = effect
  debug.render_effect(name, lift_type, lower_type)
}

/// Print strings directly, this is needed so fetched documents do not have escapes in the code examples.
pub fn inspect_result(value: v.Value(_, _)) -> String {
  case value {
    v.String(text) -> text
    _ -> simple_debug.inspect(value)
  }
}

/// Bound tool context while retaining both initial content and final diagnostics.
/// The marker makes omission explicit and tells the agent how to recover detail.
pub fn tool_result_text(text: String) -> String {
  let length = string.length(text)
  case length <= 24_000 {
    True -> text
    False ->
      string.slice(text, 0, 12_000)
      <> "\n\n[Tool result truncated: "
      <> int.to_string(length - 24_000)
      <> " characters omitted. Return a focused section or selected fields in another run to inspect the missing content.]\n\n"
      <> string.slice(text, length - 12_000, 12_000)
  }
}

pub type ToolCall {
  EvaluateStringCode(String)
}

pub type CastFailure {
  DecodeError(errors: List(decode.DecodeError))
  UnknownTool
}

pub fn describe_failure(
  failure: CastFailure,
  name: String,
  arguments: Dict(String, utils.Any),
) -> String {
  case failure {
    DecodeError(errors: _) -> {
      "Bad arguments for tool "
      <> name
      <> " arguments: "
      <> json.to_string(utils.any_to_json(utils.Object(arguments)))
    }
    UnknownTool -> {
      let message = "Failed to call tool `" <> name <> "` it is not setup."
      message
    }
  }
}

pub fn cast_tool_call(
  name: String,
  arguments: Dict(String, utils.Any),
) -> Result(ToolCall, CastFailure) {
  case name {
    "run" -> run.cast(arguments) |> to(EvaluateStringCode)
    _ -> Error(UnknownTool)
  }
}

fn to(result, call) {
  case result {
    Ok(arguments) -> Ok(call(arguments))
    Error(reason) -> Error(DecodeError(reason))
  }
}

/// Always just EYG run tools
pub fn tools() -> List(tool.Tool) {
  [run.spec()]
}

pub type Run {
  Run(steering: List(String), prior: chat.History, turn: Turn)
}

// returns run so it can be recovered
// The agent owns failure detection. The outer loop/container owns the recovery policy
pub type RunStep {
  RunContinue(run: Run, actions: List(RunAction))
  RunEnd(messages: chat.History)
  RunFailed(run: Run, reason: String)
}

/// A turn is one completion and the tool calls it requests.
/// The first turn of a run, and any turn started by steering, has a prompt.
/// A turn that only returns tool results to the model has none.
///
/// `position` is the index the turn's response will take in the chat history.
pub type Turn {
  Turn(prompt: Option(String), position: Int, status: TurnStatus)
}

pub type TurnStep {
  TurnContinue(turn: Turn, actions: List(RunAction))
  TurnEnd(
    prompt: Option(String),
    message: chat.Completion(tool.Call),
    results: List(chat.Message(tool.Call)),
  )
  TurnFailed(reason: String)
}

pub type TurnStatus {
  Thinking
  Working(response: chat.Completion(tool.Call), calls: List(RunningToolCall))
}

/// `code` is empty for a call that could not be decoded.
pub type RunningToolCall {
  RunningToolCall(id: String, code: String, execution: ToolExecution)
}

/// A call is referenced by the index its result will take in the chat history.
/// The provider's id cannot be used, providers can reuse or omit them.
pub type ToolExecution {
  Finished(String)
  Processing(ref: Int)
}

/// A completion is referenced by its turn's position.
/// A reply to a request from an aborted run is then ignored.
pub type RunAction {
  CompleteAfter(ref: Int, thread: chat.History)
  ExecuteCode(ref: Int, source: String)
}

pub type RunMessage {
  Thought(Int, Result(chat.Completion(tool.Call), String))
  Processed(Int, String)
}

pub fn run_handle(run: Run, message: RunMessage) -> RunStep {
  let Run(steering:, prior:, turn:) = run
  case turn_handle(turn, message) {
    TurnContinue(turn:, actions:) -> RunContinue(Run(..run, turn:), actions:)
    TurnEnd(prompt:, message: completion, results:) -> {
      // prior is in reverse order
      let prior = case prompt {
        Some(prompt) -> [chat.UserMessage(prompt, []), ..prior]
        None -> prior
      }
      let prior =
        list.append(list.reverse(results), [
          chat.from_completion(completion),
          ..prior
        ])
      case steering, completion.tool_calls {
        [message, ..rest], _ -> {
          let #(turn, action) = new_turn(Some(message), prior)
          RunContinue(Run(steering: rest, prior:, turn:), [action])
        }
        // The model has not seen the results of its tool calls.
        [], [_, ..] -> {
          let #(turn, action) = new_turn(None, prior)
          RunContinue(Run(..run, prior:, turn:), [action])
        }
        [], [] -> RunEnd(prior)
      }
    }
    TurnFailed(reason:) -> RunFailed(run, reason)
  }
}

// TODO agent context should be in place,
// When can model/provider be changed

// The agent will know that it is running EYG code, therefor it can accept can use types such as ir.Node(source.Location)
// All execution will be done by the caller, there can be different logic on fetching dependencies sync/async

pub fn turn_handle(turn: Turn, message: RunMessage) -> TurnStep {
  let Turn(prompt:, position:, status:) = turn
  case status, message {
    Thinking, Thought(ref, Ok(completion)) if ref == position ->
      case completion.tool_calls {
        [] -> TurnEnd(prompt, completion, [])
        calls -> {
          let #(calls, actions) =
            list.index_map(calls, fn(call, index) {
              let ref = position + 1 + index
              case prepare_tool_call(call) {
                Ok(#(id, EvaluateStringCode(code))) -> #(
                  RunningToolCall(id, code, Processing(ref)),
                  [ExecuteCode(ref, code)],
                )
                // The model is told why the call failed, nothing is executed.
                Error(reason) -> #(
                  RunningToolCall(call.id, "", Finished(reason)),
                  [],
                )
              }
            })
            |> list.unzip
          progress(turn, completion, calls, list.flatten(actions))
        }
      }
    Thinking, Thought(ref, Error(reason)) if ref == position ->
      TurnFailed(reason)
    Working(response:, calls:), Processed(ref, value) -> {
      let calls =
        list.map(calls, fn(call) {
          case call.execution {
            Processing(r) if r == ref ->
              RunningToolCall(
                ..call,
                execution: Finished(tool_result_text(value)),
              )
            _ -> call
          }
        })
      progress(turn, response, calls, [])
    }
    // A reply that does not belong to the current turn is late or repeated.
    Thinking, _ | Working(..), Thought(..) -> TurnContinue(turn, [])
  }
}

fn progress(turn: Turn, response, calls, actions) {
  case finished(calls, []) {
    Ok(results) -> TurnEnd(turn.prompt, response, results)
    Error(Nil) ->
      TurnContinue(Turn(..turn, status: Working(response, calls)), actions)
  }
}

fn finished(calls, acc) {
  case calls {
    [] -> Ok(list.reverse(acc))
    [RunningToolCall(id:, execution: Finished(text), ..), ..calls] ->
      finished(calls, [chat.ToolResultMessage(id, text, []), ..acc])
    [RunningToolCall(execution: Processing(_), ..), ..] -> Error(Nil)
  }
}

fn prepare_tool_call(call: tool.Call) -> Result(#(String, ToolCall), String) {
  let tool.FunctionCall(name:, arguments:) = call.function
  case cast_tool_call(name, arguments) {
    Ok(decoded) -> Ok(#(call.id, decoded))
    Error(reason) -> Error(describe_failure(reason, name, arguments))
  }
}

// we don't pass context through that is handled by the chat or even container
pub fn new_run(message, prior: chat.History) {
  let #(turn, action) = new_turn(Some(message), prior)
  #(Run(steering: [], prior:, turn:), action)
}

pub fn new_turn(prompt: Option(String), prior: chat.History) {
  let prior = case prompt {
    Some(message) -> [chat.UserMessage(message, []), ..prior]
    None -> prior
  }
  let position = list.length(prior)
  let turn = Turn(prompt:, position:, status: Thinking)
  #(turn, CompleteAfter(position, list.reverse(prior)))
}

/// Start the current turn again, after it failed.
pub fn run_retry(run: Run) -> #(Run, RunAction) {
  let #(turn, action) = new_turn(run.turn.prompt, run.prior)
  #(Run(..run, turn:), action)
}

/// The messages of the run so far in reverse order. The prompt and the
/// response of the current turn are included, its tool results are not.
pub fn run_messages(run: Run) -> chat.History {
  let Run(prior:, turn:, ..) = run
  let prior = case turn.prompt {
    Some(prompt) -> [chat.UserMessage(prompt, []), ..prior]
    None -> prior
  }
  case turn.status {
    Thinking -> prior
    Working(response:, ..) -> [chat.from_completion(response), ..prior]
  }
}

/// Stop the run, returning the messages to keep in reverse order.
/// The prompt of the current turn is kept, as is a response with tool calls.
/// Providers expect a result for every call so unfinished calls are recorded
/// as interrupted. Steering that was not delivered is dropped.
pub fn run_abort(run: Run) -> chat.History {
  let messages = run_messages(run)
  case run.turn.status {
    Thinking -> messages
    Working(calls:, ..) -> {
      let results =
        list.map(calls, fn(call) {
          let text = case call.execution {
            Finished(text) -> text
            Processing(_) -> "Interrupted; outcome unknown"
          }
          chat.ToolResultMessage(call.id, text, [])
        })
      list.append(list.reverse(results), messages)
    }
  }
}

pub fn run_steer(run: Run, message: String) {
  Run(..run, steering: list.append(run.steering, [message]))
}

pub fn run_code(id, code) {
  tool.Call(
    id:,
    function: tool.FunctionCall(
      name: "run",
      arguments: dict.from_list([
        #("code", utils.String(code)),
      ]),
    ),
  )
}
