//// How a model is given a task. Every way ends with a graded attempt.
////
//// - `one_shot` grades the first program the model writes. It measures the prompt.
//// - `agentic` lets the model see results and try again. It measures the agent.
//// - `repair` is the same after a program with a mistake. It measures the error messages.

import eyg/evals/grade.{type Verdict}
import eyg/evals/workspace.{type Ready, type Workspace}
import eyg/sdk
import eyg/sdk/agent
import gleam/bit_array
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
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
    /// Every program in order, one shot has at most one.
    loops: List(Loop),
    /// This includes completions without a program, such as the final message.
    usage: stream.Usage,
  )
}

/// A program the model wrote, as if it was the last one, and the tokens it took to write it.
pub type Loop {
  Loop(verdict: Verdict, usage: stream.Usage)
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
          Attempt(verdict:, code:, loops: [Loop(verdict, usage)], usage:)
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
    /// The last is first.
    loops: List(Loop),
    usage: stream.Usage,
  )
}

/// Let the agent work until it stops, the last program to return a value is graded.
/// Files and the world keep their changes between programs.
pub fn agentic(
  config: agent.Config,
  ready: Ready,
  complete: Complete,
) -> system.Effect(Attempt) {
  agent.start(config, [], message(ready, until_done))
  |> work(ready, complete, Progress(ready.workspace, None, "", [], stream.zero))
}

/// Start with a completion that was written before, its program has a mistake.
/// The loops and tokens are only for what the model does when it has read the error.
pub fn repair(
  config: agent.Config,
  ready: Ready,
  written: Response(BitArray),
  complete: Complete,
) -> system.Effect(Attempt) {
  let assert agent.Complete(reply:, ..) =
    agent.start(config, [], message(ready, until_done))
  use attempt <- system.map(
    reply(Ok(written))
    |> work(
      ready,
      complete,
      Progress(ready.workspace, None, "", [], stream.zero),
    ),
  )
  Attempt(..attempt, loops: list.drop(attempt.loops, 1))
}

fn work(turn, ready, complete: Complete, progress: Progress) {
  case turn {
    agent.Complete(request:, reply:) -> {
      use response <- system.then(complete(request))
      case response {
        // What the agent would have done next is not known, so there is no score.
        Error(reason) ->
          effect.describe_fetch_error(reason)
          |> unavailable(progress.usage)
          |> system.Done
        Ok(response.Response(status:, ..) as response) if status != 200 ->
          system.Done(unreadable(response, "HTTP " <> int.to_string(status)))
        Ok(_) -> work(reply(response), ready, complete, progress)
      }
    }
    agent.Execute(code:, usage:, reply:) -> {
      let #(text, progress) = execute(ready, code, usage, progress)
      work(reply(text), ready, complete, progress)
    }
    agent.Stopped(messages:, usage:, error:) -> {
      let Progress(latest:, code:, loops:, ..) = progress
      system.Done(case latest, loops, error {
        Some(verdict), _, _ | None, [Loop(verdict:, ..), ..], _ ->
          Attempt(verdict:, code:, loops: list.reverse(loops), usage:)
        None, [], Some(reason) -> unavailable(reason, usage)
        None, [], None ->
          no_program("replied: " <> agent.answer(messages), usage)
      })
    }
  }
}

fn execute(ready: Ready, code, usage: stream.Usage, progress: Progress) {
  let Progress(workspace: before, latest:, code: kept, loops:, usage: spent) =
    progress
  let #(result, after) = workspace.run(before, code)
  let verdict = grade.outcome(ready, after, code, result)
  let #(latest, kept) = case result {
    Ok(_) -> #(Some(verdict), code)
    Error(_) if latest == None -> #(None, code)
    Error(_) -> #(latest, kept)
  }
  let took =
    stream.Usage(usage.input - spent.input, usage.output - spent.output)
  let loops = [Loop(verdict, took), ..loops]
  let progress = Progress(workspace: after, latest:, code: kept, loops:, usage:)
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
  Attempt(grade.Unavailable(reason), "", [], usage)
}

fn no_program(reason, usage) {
  Attempt(grade.NoProgram(reason), "", [], usage)
}
