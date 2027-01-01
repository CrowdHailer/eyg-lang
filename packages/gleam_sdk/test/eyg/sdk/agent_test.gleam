import eyg/interpreter/simple_debug
import eyg/sdk
import eyg/sdk/agent
import gleam/http/response
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/sandbox
import loam/system
import midas/effect
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/llm/stream

fn config() {
  let llm = provider.Llm(provider.Ollama(ollama.local()), "test")
  agent.Config(llm:, system_prompt: "You are a test", max_completions: 3)
}

fn says(text) {
  reply([#("content", json.string(text))])
}

fn runs(code) {
  let function =
    json.object([
      #("name", json.string("run")),
      #("arguments", json.object([#("code", json.string(code))])),
    ])
  let calls = [json.object([#("function", function)])]
  reply([
    #("content", json.string("")),
    #("tool_calls", json.preprocessed_array(calls)),
  ])
}

fn reply(message) {
  let body =
    json.object([
      #("message", json.object(message)),
      #("done", json.bool(True)),
      #("prompt_eval_count", json.int(10)),
      #("eval_count", json.int(2)),
    ])
  response.new(200)
  |> response.set_body(<<json.to_string(body):utf8>>)
  |> Ok
}

pub fn the_host_answers_each_step_test() {
  let assert agent.Complete(_, reply) = agent.start(config(), [], "add")
  let assert agent.Execute("!int_add(1, 2)", _, reply) =
    reply(runs("!int_add(1, 2)"))
  let assert agent.Complete(_, reply) = reply("3")
  let assert agent.Stopped(messages, usage, None) = reply(says("It is 3"))
  assert "It is 3" == agent.answer(messages)
  assert stream.Usage(20, 4) == usage
  let assert [
    chat.UserMessage("add", []),
    chat.AssistantMessage(..),
    chat.ToolResultMessage(_, "3", []),
    chat.AssistantMessage(..),
  ] = messages
}

pub fn a_provider_failure_stops_the_agent_test() {
  let assert agent.Complete(_, reply) = agent.start(config(), [], "add")
  let assert agent.Stopped([chat.UserMessage(..)], _, Some(_)) =
    reply(Error(effect.NetworkError("offline")))
}

pub fn completions_are_limited_test() {
  let config = agent.Config(..config(), max_completions: 1)
  let assert agent.Complete(_, reply) = agent.start(config, [], "add")
  let assert agent.Execute(_, _, reply) = reply(runs("1"))
  let assert agent.Stopped(_, _, Some("Reached the limit of completions")) =
    reply("1")
}

pub fn run_an_agent_in_a_sandbox_test() {
  let session = sdk.new("/")
  let execute = fn(code, results) {
    use #(result, _session, Nil) <- system.map(sdk.check_and_run(
      session,
      code,
      sdk.on_computer(session),
      Nil,
    ))
    case result {
      Ok(value) -> #(simple_debug.inspect(value), [value, ..results])
      Error(failure) -> #(failure.message, results)
    }
  }
  let replies = [runs("perform Now(1)"), runs("perform Now({})"), says("5")]
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_now(5)
    |> sandbox.with_network(
      fn(request, state) {
        let #(requests, replies) = state
        let assert [reply, ..replies] = replies
        #(reply, #([request.body, ..requests], replies))
      },
      #([], replies),
    )
  let work =
    agent.run(agent.start(config(), [], "time?"), system.fetch, execute, [])
  let assert #(
    sandbox.Returned(#(agent.Stopped(messages, _, None), results)),
    sandbox,
  ) = sandbox.run(work, sandbox)
  assert 1 == list.length(results)
  assert 3 == list.length({ sandbox.network_state }.0)
  let assert [_, _, chat.ToolResultMessage(text:, ..), ..] = messages
  assert string.contains(text, "error")
}
