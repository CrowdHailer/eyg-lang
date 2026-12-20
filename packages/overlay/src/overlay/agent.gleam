//// The module for dealing with tool calls from an LLM
//// There is more than way to wire up an agent to user input.
//// User input is not the responsibility of this module and it handles the inner loop only.
//// 
//// ## Counter
//// The counter is an explicit Integer that is incremented to create unique refs for matching async responses to the actions that triggered them
//// The counter always needs to be returned and cannot be added to state, except the outermost container state
//// Counters return is always next to a list of actions.
//// This could be replaced with continuations but that hasn't been deemed worthwile complexity, yet. 

import eyg/analysis/type_/binding/debug
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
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
  RunContinue(run: Run, counter: Int, actions: List(TurnAction))
  RunEnd(messages: chat.History)
  RunFailed(run: Run, reason: String)
}

pub type Turn {
  Turn(input: List(chat.Message(tool.Call)), status: TurnStatus)
}

pub type TurnStep {
  TurnContinue(turn: Turn, counter: Int, actions: List(TurnAction))
  TurnEnd(
    input: List(chat.Message(tool.Call)),
    completion: chat.Completion(tool.Call),
    results: List(ToolResult),
  )
  TurnFailed(reason: String)
}

pub type TurnStatus {
  Thinking(ref: Int)
  Working(completion: chat.Completion(tool.Call), calls: List(RunningToolCall))
}

pub type RunningToolCall {
  RunningToolCall(ref: String, code: String, execution: ToolExecution)
}

pub type ToolExecution {
  Finished(String)
  Processing(ref: Int)
}

/// References are a side effect creation step
/// We are not using continuations because we want state to be introspectable so functions that need a ref take a counter
/// and are expected to use it correctly
pub type TurnAction {
  CompleteAfter(ref: Int, thread: chat.History)
  ProcessToolCall(ref: Int, source: String)
}

pub type TurnMessage {
  Thought(ref: Int, result: Result(chat.Completion(tool.Call), String))
  Processed(ref: Int, return: String)
}

// TODO move this to a container
// // doesn't need to be message
// pub fn run_action(action: RunAction) -> RunMessage {
//   let provider_llm = todo
//   let provider_context = todo
//   case action {
//     CompleteAfter(thread:) -> {
//       provider.stream_completion_request(provider_llm, provider_context, thread)
//       todo
//     }
//   }
// }

pub fn run_handle(run: Run, message: TurnMessage, counter) -> RunStep {
  let Run(steering:, prior:, turn:) = run
  case turn_handle(turn, message, counter) {
    TurnContinue(turn:, counter:, actions:) ->
      RunContinue(Run(..run, turn:), counter:, actions:)
    TurnEnd(input:, completion:, results:) -> {
      // input is not committed to the prior until the LLM has responded it might not be accepted by the llm, i.e. id's wrong or empty user prompt
      // This is the same run but a new turn

      let prior =
        list.flatten([
          [chat.from_completion(completion)],
          list.reverse(input),
          prior,
        ])
      let new =
        list.append(
          list.map(results, from_tool_result),
          list.map(steering, fn(text) { chat.UserMessage(text:, images: []) }),
        )

      case new {
        [] -> RunEnd(prior)
        new -> {
          let #(turn, counter, action) = new_turn(new, prior, counter)
          // prior is in reverse order
          RunContinue(Run(steering: [], prior:, turn:), counter, [action])
        }
      }
    }
    TurnFailed(reason:) -> RunFailed(run, reason)
  }
  // A turn finishes with tool response messages
}

// TODO agent context should be in place,
// When can model/provider be changed

// Calls should be run in parallel.
// The agent will know that it is running EYG code, therefor it can accept can use types such as ir.Node(source.Location)
// All execution will be done by the caller, there can be different logic on fetching dependencies sync/async

// The id in Processing needs to be not the one form the API,
// we need to track provider_id separate to one used internally that matches Evaluation completed messages with tool calls.

pub fn turn_handle(turn, message, counter) -> TurnStep {
  let Turn(input:, status:) = turn
  case status, message {
    Thinking(expected), Thought(got, Ok(completion)) if expected == got ->
      case completion.tool_calls {
        [] -> TurnEnd(input, completion, [])
        calls -> {
          let #(#(counter, actions), calls) =
            list.map_fold(calls, #(counter, []), fn(acc, call) {
              let #(counter, actions) = acc
              case prepare_tool_call(call) {
                Ok(#(id, EvaluateStringCode(code))) -> {
                  let #(ref, counter) = make_ref(counter)
                  let action = ProcessToolCall(ref, code)
                  let acc = #(counter, [action, ..actions])
                  #(acc, RunningToolCall(id, code, Processing(ref)))
                }
                Error(reason) -> #(
                  acc,
                  // TODO put code inside processing
                  RunningToolCall(call.id, "", Finished(reason)),
                )
              }
            })
          let status = Working(completion:, calls:)
          let turn = Turn(..turn, status:)
          TurnContinue(turn:, counter:, actions: list.reverse(actions))
        }
      }
    Thinking(expected), Thought(got, Error(reason)) if expected == got ->
      TurnFailed(reason)
    Working(completion:, calls:), Processed(ref, value) -> {
      let calls =
        list.map(calls, fn(call) {
          case call.execution {
            Processing(ref: r) if r == ref ->
              RunningToolCall(..call, execution: Finished(value))
            _ -> call
          }
        })
      case finished(calls, []) {
        Ok(results) -> TurnEnd(input:, completion:, results:)
        Error(Nil) ->
          TurnContinue(
            Turn(..turn, status: Working(completion:, calls:)),
            counter,
            [],
          )
      }
    }
    _, _ -> TurnContinue(turn, counter, [])
  }
}

fn finished(calls, acc) {
  case calls {
    [] -> Ok(list.reverse(acc))
    [RunningToolCall(ref: id, execution: Finished(text), ..), ..calls] ->
      finished(calls, [ToolResult(id, text, []), ..acc])
    [RunningToolCall(execution: Processing(_), ..), ..] -> Error(Nil)
  }
}

// TODO move this to LLM
pub type ToolResult {
  ToolResult(tool_call_id: String, text: String, images: List(String))
}

fn from_tool_result(result) {
  let ToolResult(tool_call_id:, text:, images:) = result
  chat.ToolResultMessage(tool_call_id:, text: tool_result_text(text), images:)
}

fn make_ref(counter) {
  #(counter, counter + 1)
}

fn prepare_tool_call(call: tool.Call) -> Result(#(String, ToolCall), String) {
  let tool.FunctionCall(name:, arguments:) = call.function
  case cast_tool_call(name, arguments) {
    Ok(decoded) -> Ok(#(call.id, decoded))
    Error(reason) -> Error(describe_failure(reason, name, arguments))
  }
}

// we don't pass context through that is handled by the chat or even container
pub fn new_run(message, prior: chat.History, counter) {
  let #(turn, counter, action) =
    new_turn([chat.UserMessage(text: message, images: [])], prior, counter)
  #(Run(steering: [], prior:, turn:), counter, action)
}

pub fn new_turn(input, prior: chat.History, counter: Int) {
  let #(ref, counter) = make_ref(counter)
  let turn = Turn(input, status: Thinking(ref))
  let history = list.append(list.reverse(prior), input)
  #(turn, counter, CompleteAfter(ref, history))
}

/// Stop the run, returning the messages to keep in reverse order.
/// The prompt of the current turn is kept, as is a response with tool calls.
/// Providers expect a result for every call so unfinished calls are recorded
/// as interrupted. Steering that was not delivered is dropped.
pub fn run_abort(run: Run) -> chat.History {
  let Run(prior:, turn:, ..) = run
  let prior = list.append(list.reverse(turn.input), prior)
  case turn.status {
    Thinking(..) -> prior
    Working(completion:, calls:) -> {
      let results =
        list.map(calls, fn(call) {
          let text = case call.execution {
            Finished(text) -> text
            Processing(_) -> "Interrupted; outcome unknown"
          }
          chat.ToolResultMessage(call.ref, tool_result_text(text), [])
        })
      list.append(list.reverse(results), [
        chat.from_completion(completion),
        ..prior
      ])
    }
  }
}

/// Start the current turn again, after it failed.
pub fn run_retry(run: Run, counter) -> #(Run, Int, TurnAction) {
  let #(turn, counter, action) = new_turn(run.turn.input, run.prior, counter)
  #(Run(..run, turn:), counter, action)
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
