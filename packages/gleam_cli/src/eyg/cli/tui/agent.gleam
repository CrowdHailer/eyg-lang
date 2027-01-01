//// Chat with the overlay agent in the TUI.
//// Actions of the chat are performed one at a time, so the agent's programs never run at the same time.
//// What the code of a tool call writes is shown under the call as it is written, the agent is given the value it returns.
//// Each completion is streamed, the reply so far is shown while the llm writes it.

import eyg/cli/internal/roles
import eyg/cli/tui/code
import eyg/cli/tui/settings
import eyg/sdk/runtime
import gleam/bool as gleam_bool
import gleam/dict.{type Dict}
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import loam/system
import midas/effect
import morph/terminal/textarea
import ogre/origin
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm_chat
import overlay/llm/provider
import overlay/llm/stream
import overlay/llm/tool
import overlay/terminal

pub type Agent {
  Agent(
    chat: chat.Chat,
    provider_name: String,
    settings: settings.Settings,
    // The latest chat completion's input plus output tokens, shown against the limit.
    context_tokens: Int,
    // Only replace messages in requests. Keep the full chat for scrollback.
    omitted: Int,
    summary: String,
    compacting: Option(Compaction),
    idle: Option(Int),
    counter: Int,
    failures: List(String),
    output: Int,
    // Actions waiting for the one being performed.
    queue: List(agent.TurnAction),
    performing: Option(Int),
    // The completion being performed as far as it has been streamed.
    streamed: Option(stream.Stream),
    // Tenths of a second the action has been performed for, to show it is still working.
    ticks: Int,
    // Shown after the conversation until the next message, such as that the agent was stopped.
    notice: Option(String),
    checking: Option(code.Check),
    // Action refs for the current batch, and output retained across batches.
    log_keys: Dict(Int, terminal.LogKey),
    logs: Dict(terminal.LogKey, List(String)),
    draft: textarea.Textarea,
    // Lines scrolled back from the end of the conversation.
    scroll: Int,
  )
}

pub type Compaction {
  Compaction(resume: Int, count: Int, pending: llm_chat.History)
}

pub type Message {
  /// The response of the provider has arrived, its body is the completion streamed.
  Retry(ref: Int, request: request.Request(BitArray))
  Streaming(ref: Int, body: Result(system.Body, String))
  /// The next chunk of the completion and the rest of it, or nothing at its end.
  Streamed(ref: Int, chunk: Result(Option(#(BitArray, system.Body)), String))
  Thought(ref: Int, result: Result(llm_chat.Completion(tool.Call), String))
  /// The code of a tool call wrote a line or returned.
  Ran(ref: Int, step: code.Step)
  Tick(ref: Int)
}

const tick = 100

pub fn new(
  settings: settings.Settings,
  provider_name: String,
  llm: provider.Llm,
) -> Agent {
  let chat =
    chat.Chat(
      ..chat.new(llm),
      tool_result_limit: settings.limit(settings, "outputChars", 16_000),
    )
  Agent(
    chat:,
    provider_name:,
    settings:,
    context_tokens: 0,
    omitted: 0,
    summary: "",
    compacting: None,
    idle: None,
    counter: 0,
    failures: [],
    output: 0,
    queue: [],
    performing: None,
    streamed: None,
    ticks: 0,
    notice: None,
    checking: None,
    log_keys: dict.new(),
    logs: dict.new(),
    draft: textarea.new(),
    scroll: 0,
  )
}

/// Nothing is written in the message being drafted.
pub fn empty_draft(agent: Agent) -> Bool {
  textarea.value(agent.draft) == ""
}

pub fn scroll_by(agent: Agent, lines: Int, limit: Int) -> Agent {
  // The terminal or draft may have resized since the last scroll.
  let visible = int.min(agent.scroll, limit)
  Agent(..agent, scroll: int.clamp(visible + lines, 0, limit))
}

pub fn key(
  agent: Agent,
  key: String,
  context: #(runtime.Context, origin.Origin),
) -> #(Agent, List(system.Effect(Message))) {
  let Agent(chat:, counter:, draft:, ..) = agent
  case key {
    // A message sent while the agent is working steers it.
    "enter" -> send(agent, chat.prompt, context)
    // A follow up is sent when the agent would otherwise stop.
    "tab" -> send(agent, chat.follow_up, context)
    "esc" ->
      case chat.status {
        chat.Ready -> #(agent, [])
        chat.Running(..) | chat.Failed(..) -> stop(agent, "stopped")
      }
    "ctrl+r" -> {
      let #(chat, counter, actions) = chat.retry(chat, counter)
      queue(Agent(..agent, chat:, counter:), actions, context)
    }
    "end" if agent.scroll > 0 -> #(Agent(..agent, scroll: 0), [])
    _ ->
      case textarea.key(draft, key) {
        Ok(draft) -> #(Agent(..agent, draft:), [])
        Error(Nil) -> #(agent, [])
      }
  }
}

fn send(agent: Agent, submit, context) {
  let Agent(chat:, counter:, draft:, ..) = agent
  let agent = case chat.status {
    chat.Running(..) -> agent
    _ -> Agent(..agent, failures: [])
  }
  case submit(chat, textarea.value(draft), counter) {
    Ok(#(chat, counter, actions)) ->
      Agent(
        ..agent,
        chat:,
        counter:,
        draft: textarea.new(),
        scroll: 0,
        notice: None,
      )
      |> queue(actions, context)
    Error(Nil) -> #(agent, [])
  }
}

pub fn paste(agent: Agent, text: String) -> Agent {
  Agent(..agent, draft: textarea.insert(agent.draft, text))
}

pub fn update(
  agent: Agent,
  message: Message,
  context: #(runtime.Context, origin.Origin),
) -> #(Agent, List(system.Effect(Message))) {
  let Agent(chat:, counter:, performing:, ticks:, streamed:, ..) = agent
  case message {
    Retry(ref, req) if performing == Some(ref) -> #(agent, [
      complete(req, ref, False),
    ])
    Retry(..) -> #(agent, [])
    Streaming(ref:, body: Ok(body)) if performing == Some(ref) -> {
      let streamed = Some(stream.new(chat.llm.provider))
      #(Agent(..agent, streamed:, idle: Some(0)), [read(ref, body)])
    }
    Streamed(ref:, chunk: Ok(Some(#(chunk, rest)))) if performing == Some(ref) -> {
      let streamed = option.map(streamed, stream.push(_, chunk))
      case streamed {
        Some(partial) if partial.error != "" ->
          update(agent, Thought(ref, Error(partial.error)), context)
        _ -> #(Agent(..agent, streamed:, idle: Some(0)), [read(ref, rest)])
      }
    }
    Streamed(ref:, chunk: Ok(None)) if performing == Some(ref) -> {
      case
        streamed
        |> option.to_result("Missing response")
        |> result.try(stream.finish)
      {
        Error(reason) -> update(agent, Thought(ref, Error(reason)), context)
        Ok(final) -> {
          let context_tokens = case agent.compacting {
            None -> final.usage.input + final.usage.output
            Some(_) -> agent.context_tokens
          }
          update(
            Agent(..agent, context_tokens:),
            Thought(ref, Ok(final.completion)),
            context,
          )
        }
      }
    }
    Streaming(ref:, body: Error(reason))
    | Streamed(ref:, chunk: Error(reason)) ->
      update(agent, Thought(ref, Error(reason)), context)
    // The action was stopped.
    Streaming(..) | Streamed(..) -> #(agent, [])
    Tick(ref:) ->
      case performing == Some(ref) {
        True -> {
          let idle = option.map(agent.idle, fn(ms) { ms + tick })
          let max = settings.limit(agent.settings, "idleMs", 30_000)
          use <- gleam_bool.lazy_guard(option.unwrap(idle, 0) >= max, fn() {
            update(agent, Thought(ref, Error("Provider timed out")), context)
          })
          case
            ticks >= settings.limit(agent.settings, "actionSeconds", 120) * 10
          {
            True -> stop(agent, "Action time limit reached")
            False -> #(Agent(..agent, ticks: ticks + 1, idle:), [wait(ref)])
          }
        }
        False -> #(agent, [])
      }
    Thought(ref:, result:) if performing == Some(ref) ->
      case agent.compacting {
        None ->
          chat.from_llm(chat, #(ref, result), counter)
          |> replied(agent, context)
        Some(Compaction(resume, count, pending)) -> {
          let agent = Agent(..agent, compacting: None)
          case result {
            Ok(llm_chat.Completion(content:, tool_calls: [], ..))
              if content != ""
            -> {
              let compacted =
                Agent(
                  ..agent,
                  omitted: count,
                  summary: content,
                  context_tokens: 0,
                )
              send_chat(compacted, resume, pending, context)
            }
            _ -> {
              let reason = result.unwrap_error(result, "Invalid summary")
              chat.from_llm(chat, #(resume, Error(reason)), counter)
              |> replied(agent, context)
            }
          }
        }
      }
    Ran(ref:, step: code.Wrote(text:, next:)) if performing == Some(ref) -> {
      let output = agent.output + string.length(text) + 1
      use <- gleam_bool.lazy_guard(output > chat.tool_result_limit, fn() {
        stop(agent, "Output limit reached")
      })
      let agent = Agent(..agent, output:)
      let assert Ok(key) = dict.get(agent.log_keys, ref)
      let logs =
        dict.upsert(agent.logs, key, fn(lines) {
          [text, ..option.unwrap(lines, [])]
        })
      #(Agent(..agent, logs:), [system.map(next, Ran(ref, _))])
    }
    Ran(ref:, step: code.ImportsRead(check)) if performing == Some(ref) -> #(
      Agent(..agent, checking: Some(check)),
      [],
    )
    Ran(ref:, step: code.Returned(result:)) if performing == Some(ref) -> {
      let text = case result {
        Ok(text) | Error(text) -> text
      }
      let failures = case result {
        Error(_) -> [text, ..list.take(agent.failures, 2)]
        Ok(_) -> []
      }
      chat.from_evaluation(chat, ref, text, counter)
      |> replied(Agent(..agent, failures:), context)
    }
    // Ignore late replies and continuations after the agent was stopped.
    Thought(..) | Ran(..) -> #(agent, [])
  }
}

fn replied(return, agent: Agent, context) {
  let #(chat, counter, actions) = return
  Agent(..agent, chat:, counter:, performing: None, streamed: None)
  |> queue(actions, context)
}

fn wait(ref) {
  system.wait(tick) |> system.map(fn(_) { Tick(ref) })
}

fn queue(agent: Agent, actions, context) {
  let log_keys = case actions {
    [agent.ProcessToolCall(..), ..] -> terminal.log_keys(agent.chat)
    [agent.CompleteAfter(..), ..] -> dict.new()
    [] -> agent.log_keys
  }
  Agent(..agent, log_keys:, queue: list.append(agent.queue, actions))
  |> next(context)
}

fn next(agent: Agent, context) -> #(Agent, List(system.Effect(Message))) {
  case agent {
    Agent(performing: None, failures: [a, b, c], ..) if a == b && b == c ->
      stop(agent, "Same error three times")
    Agent(performing: None, queue: [action, ..queue], ..) -> {
      let agent = Agent(..agent, output: 0, queue:)
      case action {
        agent.CompleteAfter(ref:, thread:) ->
          prepare(agent, ref, thread, context)
        agent.ProcessToolCall(ref:, source:, ..) -> #(
          Agent(
            ..agent,
            idle: None,
            performing: Some(ref),
            ticks: 0,
            checking: Some(code.prepare(source)),
          ),
          [wait(ref)],
        )
      }
    }
    _ -> #(agent, [])
  }
}

fn start(agent, ref, effect) {
  #(Agent(..agent, performing: Some(ref), streamed: None, ticks: 0), [
    effect,
    wait(ref),
  ])
}

fn send_request(agent, ref, req) {
  start(Agent(..agent, idle: Some(0)), ref, complete(req, ref, True))
}

fn send_chat(agent: Agent, ref, recent, context) {
  let messages = case agent.summary {
    "" -> recent
    text -> [
      llm_chat.UserMessage("Earlier conversation summary:\n" <> text, []),
      ..recent
    ]
  }
  let messages =
    provider.replay_messages(messages, agent.settings.replay_thinking)
  let #(runtime_context, origin) = context
  let prompt = system_prompt(runtime_context, origin)
  let req =
    provider.stream_completion_request(
      agent.chat.llm,
      prompt,
      messages,
      agent.tools(),
    )
  send_request(agent, ref, req)
}

fn system_prompt(context: runtime.Context, origin) {
  let effects = runtime.interfaces(context)
  agent.system_prompt(origin, effects)
  <> "\nActive role: "
  <> roles.name(context.role)
}

// Input plus output tokens of the latest reply at which compaction starts.
pub fn context_limit(agent: Agent) -> Int {
  settings.limit(agent.settings, "contextTokens", 500_000)
}

fn prepare(agent: Agent, ref, thread, context) {
  let recent = list.drop(thread, agent.omitted)
  let limit = context_limit(agent)
  // Keep the pending input together with the assistant that called its tools.
  let assert chat.Running(run:, ..) = agent.chat.status
  let count = case run.turn.input {
    [llm_chat.ToolResultMessage(..), ..] -> list.length(run.prior) - 1
    _ -> list.length(run.prior)
  }
  use <- gleam_bool.lazy_guard(
    agent.context_tokens < limit || count <= agent.omitted,
    fn() { send_chat(agent, ref, recent, context) },
  )
  let #(older, pending) = list.split(recent, count - agent.omitted)
  let transcript =
    agent.summary <> "\n" <> string.join(list.map(older, describe), "\n")
  let req = summary_request(agent.chat.llm, transcript)
  let id = agent.counter
  let compacting = Some(Compaction(ref, count, pending))
  send_request(Agent(..agent, counter: id + 1, compacting:), id, req)
}

fn describe(message) {
  case message {
    llm_chat.UserMessage(text:, ..) -> "User: " <> text
    llm_chat.AssistantMessage(text:, tool_calls:, ..) -> {
      let calls =
        list.map(tool_calls, fn(call: tool.Call) {
          case
            agent.cast_tool_call(call.function.name, call.function.arguments)
          {
            Ok(agent.EvaluateStringCode(code)) -> "\nRun: " <> code
            Error(_) -> "\nInvalid tool call"
          }
        })
      "Assistant: " <> text <> string.concat(calls)
    }
    llm_chat.ToolResultMessage(text:, ..) -> "Result: " <> text
  }
}

fn summary_request(llm, text) {
  let prompt =
    "Summarize the conversation for the next assistant. Preserve the user's goal, constraints, progress, relevant files and next steps. Be concise. Do not continue the task."
  provider.stream_completion_request(
    llm,
    prompt,
    [llm_chat.UserMessage(text, [])],
    [],
  )
}

// The response of the provider, its body is read as it arrives.
fn complete(req, ref, retry) {
  use response <- system.then(system.fetch_stream(req))
  case response {
    Ok(response) -> {
      let delay = case response.get_header(response, "retry-after") {
        Error(_) -> 500
        Ok(value) -> int.parse(value) |> result.unwrap(4) |> int.multiply(1000)
      }
      case response.status {
        429 | 502 | 503 | 504 if retry && delay >= 0 && delay <= 3000 ->
          system.wait(delay) |> system.map(fn(_) { Retry(ref, req) })
        _ ->
          system.Done(Streaming(
            ref,
            stream.check_status(response.status)
              |> result.replace(response.body),
          ))
      }
    }
    Error(reason) ->
      system.Done(Streaming(
        ref,
        Error(
          "request to "
          <> uri.to_string(request.to_uri(req))
          <> " failed: "
          <> effect.describe_fetch_error(reason),
        ),
      ))
  }
}

fn read(ref, body) {
  use chunk <- system.map(system.read_chunk(body))
  Streamed(
    ref,
    result.map_error(chunk, fn(reason) {
      "Incomplete or invalid provider stream: "
      <> effect.describe_fetch_error(reason)
    }),
  )
}

fn stop(agent: Agent, reason) {
  #(
    Agent(
      ..agent,
      chat: chat.abort(agent.chat),
      queue: [],
      checking: None,
      log_keys: dict.new(),
      failures: [],
      idle: None,
      performing: None,
      compacting: None,
      streamed: None,
      notice: Some(reason),
    ),
    [],
  )
}

pub fn clear(current: Agent) {
  let fresh = new(current.settings, current.provider_name, current.chat.llm)
  Agent(..fresh, counter: current.counter)
}
