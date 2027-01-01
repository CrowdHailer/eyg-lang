import eyg/evals/task
import eyg/evals/workspace
import eyg/sdk
import eyg/sdk/agent
import gleam/http/response
import gleam/json
import gleam/list
import loam/sandbox
import loam/system
import overlay/llm/provider
import overlay/llm/provider/ollama

/// Load a task from files that only exist in the test.
pub fn ready(files: List(#(String, String))) -> workspace.Ready {
  let files =
    list.map(files, fn(file) { #("/evals/tasks/tier/one/" <> file.0, file.1) })
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/evals")
    |> sandbox.with_files(files)
  let work = {
    use task <- system.then(task.load("/evals/tasks", "tier/one"))
    use task <- system.try(task)
    workspace.prepare(sdk.new("/evals"), task)
  }
  let assert #(sandbox.Returned(Ok(ready)), _) = sandbox.run(work, sandbox)
  ready
}

/// The answer is 3.
pub fn sum() -> workspace.Ready {
  ready([#("prompt.md", "Add 1 and 2"), #("expected.eyg", "3")])
}

/// The server adds the length of each request path to its state and replies with it.
pub const world =
  "let fetch = (request, state) -> {
  let state = !int_add(state, !string_length(request.path))
  {response: Ok({status: state, headers: [], body: request.body}), state}
}
{state: 0, fetch, inspect: (state) -> { state }}"

pub const get =
  "let get = (path) -> {
  match perform Fetch({method: GET({}), scheme: HTTPS({}), host: \"a.test\", port: None({}), path, query: None({}), headers: [], body: !string_to_binary(\"\")}) {
    Ok({status}) -> { status }
    Error(_) -> { -1 }
  }
}
"

pub fn config() {
  let llm = provider.Llm(provider.Ollama(ollama.cloud("secret")), "test")
  agent.Config(llm:, system_prompt: "You are a test", max_completions: 5)
}

pub fn says(text) {
  reply([#("content", json.string(text))])
}

pub fn runs(code) {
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
  Ok(response.Response(200, [], <<json.to_string(body):utf8>>))
}
