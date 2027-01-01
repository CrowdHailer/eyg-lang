//// A headless coding agent.
////
//// The agent stops when it needs a completion or the result of running code.
//// The host decides how to get each one, so completions can come from a provider while the
//// code runs in a sandbox, or both can be replayed from a recording.

import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import loam/system
import midas/effect
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream
import overlay/llm/tool

pub type Config {
  Config(
    llm: provider.Llm,
    system_prompt: String,
    /// Completions the agent can ask for before it is stopped.
    max_completions: Int,
  )
}

pub type Turn {
  Complete(
    request: Request(BitArray),
    reply: fn(Result(Response(BitArray), effect.FetchError)) -> Turn,
  )
  /// The usage is for everything so far, a host can stop here to keep to a budget.
  Execute(code: String, usage: stream.Usage, reply: fn(String) -> Turn)
  /// Messages are in order, the error is why the agent did not finish.
  Stopped(messages: chat.History, usage: stream.Usage, error: Option(String))
}

type State {
  State(
    config: Config,
    run: agent.Run,
    counter: Int,
    asked: Int,
    usage: stream.Usage,
  )
}

pub fn start(config: Config, prior: chat.History, message: String) -> Turn {
  let #(run, counter, action) = agent.new_run(message, list.reverse(prior), 0)
  next(State(config, run, counter, 0, stream.zero), [action])
}

fn next(state: State, actions) -> Turn {
  let State(config:, asked:, ..) = state
  case actions {
    [] -> stopped(state, "The agent is waiting for nothing")
    [agent.CompleteAfter(..), ..] if asked >= config.max_completions ->
      stopped(state, "Reached the limit of completions")
    [agent.CompleteAfter(ref:, thread:), ..rest] -> {
      // Streaming keeps the connection in use while a long reply is written.
      provider.stream_completion_request(
        config.llm,
        config.system_prompt,
        thread,
        agent.tools(),
      )
      |> Complete(fn(response) {
        let #(completion, usage) = case read(config.llm.provider, response) {
          Ok(#(completion, usage)) -> #(Ok(completion), usage)
          Error(reason) -> #(Error(reason), stream.zero)
        }
        State(..state, asked: asked + 1, usage: stream.add(state.usage, usage))
        |> handle(agent.Thought(ref, completion), rest)
      })
    }
    [agent.ProcessToolCall(ref:, source:, ..), ..rest] ->
      Execute(source, state.usage, fn(result) {
        handle(state, agent.Processed(ref, result), rest)
      })
  }
}

fn handle(state: State, message, queue) {
  let limit = agent.default_tool_result_limit
  case agent.run_handle(state.run, message, state.counter, limit) {
    agent.RunContinue(run:, counter:, actions:) ->
      next(State(..state, run:, counter:), list.append(queue, actions))
    agent.RunEnd(messages:) ->
      Stopped(list.reverse(messages), state.usage, None)
    agent.RunFailed(run:, reason:) -> stopped(State(..state, run:), reason)
  }
}

fn stopped(state: State, reason) {
  let messages = agent.run_messages(state.run) |> list.reverse
  Stopped(messages, state.usage, Some(reason))
}

/// Read a whole streamed reply.
pub fn read(
  from: provider.Provider,
  response: Result(Response(BitArray), effect.FetchError),
) -> Result(#(chat.Completion(tool.Call), stream.Usage), String) {
  use response <- result.try(result.map_error(
    response,
    effect.describe_fetch_error,
  ))
  use Nil <- result.try(stream.check_status(response.status))
  use final <- result.map(
    stream.new(from) |> stream.push(response.body) |> stream.finish,
  )
  #(final.completion, final.usage)
}

/// Run an agent to the end.
/// Use `system.fetch` to get completions from the provider.
pub fn run(
  turn: Turn,
  complete: fn(Request(BitArray)) ->
    system.Effect(Result(Response(BitArray), effect.FetchError)),
  execute: fn(String, s) -> system.Effect(#(String, s)),
  acc: s,
) -> system.Effect(#(Turn, s)) {
  case turn {
    Stopped(..) -> system.Done(#(turn, acc))
    Complete(request:, reply:) -> {
      use response <- system.then(complete(request))
      run(reply(response), complete, execute, acc)
    }
    Execute(code:, reply:, ..) -> {
      use #(text, acc) <- system.then(execute(code, acc))
      run(reply(text), complete, execute, acc)
    }
  }
}

/// The final message of an agent.
pub fn answer(messages: chat.History) -> String {
  list.last(messages) |> result.map(chat.text) |> result.unwrap("")
}
