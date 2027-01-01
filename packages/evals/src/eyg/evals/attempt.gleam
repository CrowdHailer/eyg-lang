//// How a model is given a task. Every way ends with a graded attempt.
////
//// - `one_shot` grades the first program the model writes. It measures the prompt.
//// - `agentic` lets the model see results and try again. It measures the agent.

import eyg/evals/grade.{type Verdict}
import eyg/evals/workspace.{type Ready, type Workspace}
import eyg/sdk
import eyg/sdk/agent
import gleam/bit_array
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/system
import midas/effect
import overlay/agent as tools
import overlay/llm/stream
import overlay/tools/run

pub type Attempt {
  Attempt(
    verdict: Verdict,
    /// The program that was graded.
    code: String,
    /// The verdict of the first program, the same as verdict for one shot.
    first: Option(Verdict),
    runs: Int,
    usage: stream.Usage,
  )
}

/// How to get a completion: from a provider or from a recording.
pub type Complete =
  fn(Request(BitArray)) ->
    system.Effect(Result(Response(BitArray), effect.FetchError))

/// Say how the answer is given, the system prompt is for any task so does not say.
fn message(ready: Ready, rules) {
  ready.task.prompt <> "\n\n" <> rules
}

const once =
  "Answer with one call to run: a complete program that works out the answer and returns it as its value. Do not work out the answer yourself, a program with the answer written in it is marked as wrong. You will not see the result or get a second call."

/// Agents like to check an answer that is right already, so say which program counts.
const until_done =
  "Call run as often as you need. Your answer is the value of the last program that you run, so check your work before it and not after. End with a program that works out the value that was asked for and returns nothing else. The text of your reply is not read."

/// Grade the first call of the run tool.
pub fn one_shot(
  config: agent.Config,
  ready: Ready,
  complete: Complete,
) -> system.Effect(Attempt) {
  let assert agent.Complete(request:, reply:) =
    agent.start(config, [], message(ready, once))
  use response <- system.map(complete(request))
  case response {
    Error(reason) ->
      unavailable(effect.describe_fetch_error(reason), stream.zero)
    Ok(response) ->
      case agent.read(config.llm.provider, Ok(response)), reply(Ok(response)) {
        Error(reason), _ -> unreadable(response, reason)
        Ok(#(_, usage)), agent.Execute(code:, ..) -> {
          let verdict = grade.program(ready, code)
          Attempt(verdict:, code:, first: Some(verdict), runs: 1, usage:)
        }
        Ok(#(completion, usage)), _ ->
          no_program("replied: " <> completion.content, usage)
      }
  }
}

/// The state while an agent works.
type Progress {
  Progress(
    workspace: Workspace,
    /// The last program to return a value.
    latest: Option(Verdict),
    code: String,
    first: Option(Verdict),
    runs: Int,
  )
}

/// Let the agent work until it stops, the last program to return a value is graded.
/// Files and the world keep their changes between programs.
pub fn agentic(
  config: agent.Config,
  ready: Ready,
  complete: Complete,
) -> system.Effect(Attempt) {
  let turn = agent.start(config, [], message(ready, until_done))
  let progress = Progress(ready.workspace, None, "", None, 0)
  use #(turn, progress) <- system.map(agent.run(
    turn,
    complete,
    fn(code, progress) { system.Done(execute(ready, code, progress)) },
    progress,
  ))
  let assert agent.Stopped(messages:, usage:, error:) = turn
  let Progress(latest:, code:, first:, runs:, ..) = progress
  case latest, error, first {
    Some(verdict), _, _ -> Attempt(verdict:, code:, first:, runs:, usage:)
    None, _, Some(verdict) -> Attempt(verdict:, code:, first:, runs:, usage:)
    None, Some(reason), None -> unavailable(reason, usage)
    None, None, None -> no_program("replied: " <> agent.answer(messages), usage)
  }
}

fn execute(ready: Ready, code, progress: Progress) {
  let Progress(workspace: before, latest:, code: kept, first:, runs:) = progress
  let #(result, after) = workspace.run(before, code)
  let verdict = grade.outcome(ready, after, code, result)
  let #(latest, kept) = case result {
    Ok(_) -> #(Some(verdict), code)
    Error(_) if latest == None -> #(None, code)
    Error(_) -> #(latest, kept)
  }
  let first = option.or(first, Some(verdict))
  let progress =
    Progress(workspace: after, latest:, code: kept, first:, runs: runs + 1)
  #(report(before, after, result), progress)
}

/// What the agent is told, the same text that the run tool returns elsewhere.
fn report(before: Workspace, after: Workspace, result) {
  let result = case result {
    Ok(value) -> tools.inspect_result(value)
    Error(sdk.Failure(message:, ..)) -> message
  }
  let written =
    list.length(after.sandbox.stdout) - list.length(before.sandbox.stdout)
  run.report(list.take(after.sandbox.stdout, written), result)
}

/// Grade a program that is known to pass.
pub fn check(ready: Ready, code: String) -> Result(Nil, String) {
  case grade.program(ready, code) {
    grade.Passed -> Ok(Nil)
    verdict ->
      [ready.task.name, grade.label(verdict), grade.detail(verdict)]
      |> string.join(": ")
      |> Error
  }
}

fn unreadable(response: Response(BitArray), reason) {
  case response.status {
    // The provider could not read what the model wrote, for example a broken tool call.
    200 -> no_program(reason, stream.zero)
    _ -> {
      let text = bit_array.to_string(response.body) |> result.unwrap("")
      let reason = string.trim(reason <> " " <> string.slice(text, 0, 300))
      unavailable(reason, stream.zero)
    }
  }
}

fn unavailable(reason, usage) {
  Attempt(grade.Unavailable(reason), "", None, 0, usage)
}

fn no_program(reason, usage) {
  Attempt(grade.NoProgram(reason), "", None, 0, usage)
}
