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
import touch_grass/interface

/// Construct the system prompt for an agent
pub fn system_prompt(
  origin: Origin,
  effects: List(interface.Interface(a, b)),
  readme: String,
) -> String {
  "Answer concisely in Djot. Show code only if requested.
Call the external run tool to execute EYG. Example arguments:
{\"code\":\"!int_add(2, 3)\"}
Never call run inside EYG. Wait for the result.
Each program starts with only context. Return the value directly.
Use calls instead of infix operators, newlines instead of semicolons, and braces around every branch body:
let double = (n) -> { !int_add(n, n) }
double(21)

Read UTF-8:
match perform ReadFile({path: \"file.txt\", offset: 0, limit: 4096}) {
  Ok(bytes) -> { match !string_from_binary(bytes) {
    Ok(text) -> { text }
    Error(_) -> { \"decode error\" }
  } }
  Error(reason) -> { reason }
}
For a requested write, return this effect directly without a match:
perform WriteFile({path: \"file.txt\", contents: !string_to_binary(\"hello\")})

Use @name for published packages. Inspect @name for exports.
Skip guide downloads for common tasks. If unsure and network access is permitted, consult " <> origin.to_string(
    origin,
  ) <> "/llms.txt.
Use perform only for these EYG effects. Policy applies. On denial, report it and stop.

"
  |> string.append(
    effects
    |> list.map(describe_effect)
    |> string.join("\n"),
  ) <> "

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

pub const default_tool_result_limit = 24_000

pub fn tool_result_text(text: String) -> String {
  limit_tool_result(text, default_tool_result_limit)
}

// Bound the result once, when the call finishes. Both completed and interrupted
// batches keep the initial content and the final diagnostics.
fn limit_tool_result(text: String, limit: Int) -> String {
  let length = string.length(text)
  case length <= limit {
    True -> text
    False -> {
      let start = limit / 2
      let end = limit - start
      string.slice(text, 0, start)
      <> "\n\n[Tool result truncated: "
      <> int.to_string(length - limit)
      <> " characters omitted. Return a focused section or selected fields in another run to inspect the missing content.]\n\n"
      <> string.slice(text, length - end, end)
    }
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
  RunningToolCall(id: String, code: String, execution: ToolExecution)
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
  /// `ref` is internal, id is from the provider.
  ProcessToolCall(ref: Int, id: String, source: String)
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

pub fn run_handle(
  run: Run,
  message: TurnMessage,
  counter,
  result_limit,
) -> RunStep {
  let Run(steering:, prior:, turn:) = run
  case turn_handle(turn, message, counter, result_limit) {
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

pub fn turn_handle(turn, message, counter, result_limit) -> TurnStep {
  let Turn(input:, status:) = turn
  let finish = fn(text) { Finished(limit_tool_result(text, result_limit)) }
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
                  let action = ProcessToolCall(ref:, id:, source: code)
                  let acc = #(counter, [action, ..actions])
                  #(acc, RunningToolCall(id, code, Processing(ref)))
                }
                Error(reason) -> #(
                  acc,
                  // TODO put code inside processing
                  RunningToolCall(call.id, "", finish(reason)),
                )
              }
            })
          case finished(calls, []) {
            // Finish immediatly if all errors
            Ok(results) -> TurnEnd(input:, completion:, results:)
            Error(Nil) -> {
              let status = Working(completion:, calls:)
              let turn = Turn(..turn, status:)
              TurnContinue(turn:, counter:, actions: list.reverse(actions))
            }
          }
        }
      }
    Thinking(expected), Thought(got, Error(reason)) if expected == got ->
      TurnFailed(reason)
    Working(completion:, calls:), Processed(ref, value) -> {
      let calls =
        list.map(calls, fn(call) {
          case call.execution {
            Processing(ref: r) if r == ref ->
              RunningToolCall(..call, execution: finish(value))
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
    [RunningToolCall(id:, execution: Finished(text), ..), ..calls] ->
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
  chat.ToolResultMessage(tool_call_id:, text:, images:)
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

/// The messages of the run so far in reverse order. The input and the
/// completion of the current turn are included, its tool results are not.
pub fn run_messages(run: Run) -> chat.History {
  let Run(prior:, turn:, ..) = run
  let prior = list.append(list.reverse(turn.input), prior)
  case turn.status {
    Thinking(..) -> prior
    Working(completion:, ..) -> [chat.from_completion(completion), ..prior]
  }
}

/// Stop the run, returning the messages to keep in reverse order.
/// Providers expect a result for every call so unfinished calls are recorded
/// as interrupted. Steering that was not delivered is dropped.
pub fn run_abort(run: Run) -> chat.History {
  let messages = run_messages(run)
  case run.turn.status {
    Thinking(..) -> messages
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
