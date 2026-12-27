//// Chat with the overlay agent in the TUI.
//// The agent uses the same configuration and effect policy as `eyg overlay`.
//// Actions of the chat are performed one at a time, so the agent's programs never run at the same time.
//// What the code of a tool call writes is shown under the call as it is written, the agent is given the value it returns.
//// Each completion is streamed, the reply so far is shown while the llm writes it.

import eyg/cli/overlay
import eyg/cli/tui/code
import eyg/cli/tui/settings
import gleam/bit_array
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
import loam/execute
import loam/system
import midas/effect
import morph/terminal/textarea
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm_chat
import overlay/llm/provider
import overlay/llm/stream
import overlay/llm/tool
import overlay/terminal
import touch_grass/harness/computer as harness

pub type Agent {
  Agent(
    session: overlay.Session(harness.Effect),
    chat: chat.Chat,
    profile: String,
    settings: settings.Settings,
    usage: stream.Usage,
    // Only replace messages in requests. Keep the full chat for scrollback.
    omitted: Int,
    summary: String,
    compacting: Option(Compaction),
    idle: Option(Int),
    policy_name: String,
    trusted: Bool,
    original: overlay.Session(harness.Effect),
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
    eyg_state: execute.State,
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
  session: overlay.Session(harness.Effect),
  eyg_state: execute.State,
  settings: settings.Settings,
) -> Agent {
  let chat =
    chat.Chat(
      ..chat.new(session.llm, session.provider_context),
      tool_result_limit: settings.limit(settings, "outputChars", 16_000),
    )
  Agent(
    session:,
    chat:,
    profile: "project",
    settings:,
    usage: stream.zero,
    omitted: 0,
    summary: "",
    compacting: None,
    idle: None,
    policy_name: "custom",
    trusted: True,
    original: session,
    counter: 0,
    failures: [],
    output: 0,
    queue: [],
    performing: None,
    streamed: None,
    ticks: 0,
    notice: None,
    eyg_state:,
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
) -> #(Agent, List(system.Effect(Message))) {
  let Agent(chat:, counter:, draft:, ..) = agent
  case key {
    // A message sent while the agent is working steers it.
    "enter" -> send(agent, chat.prompt)
    // A follow up is sent when the agent would otherwise stop.
    "tab" -> send(agent, chat.follow_up)
    "esc" ->
      case chat.status {
        chat.Ready -> #(agent, [])
        chat.Running(..) | chat.Failed(..) -> stop(agent, "stopped")
      }
    "ctrl+r" -> {
      let #(chat, counter, actions) = chat.retry(chat, counter)
      queue(Agent(..agent, chat:, counter:), actions)
    }
    "end" if agent.scroll > 0 -> #(Agent(..agent, scroll: 0), [])
    _ ->
      case textarea.key(draft, key) {
        Ok(draft) -> #(Agent(..agent, draft:), [])
        Error(Nil) -> #(agent, [])
      }
  }
}

fn send(agent: Agent, submit) {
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
      |> queue(actions)
    Error(Nil) -> #(agent, [])
  }
}

pub fn paste(agent: Agent, text: String) -> Agent {
  Agent(..agent, draft: textarea.insert(agent.draft, text))
}

pub fn update(
  agent: Agent,
  message: Message,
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
          update(agent, Thought(ref, Error(partial.error)))
        _ -> #(Agent(..agent, streamed:, idle: Some(0)), [read(ref, rest)])
      }
    }
    Streamed(ref:, chunk: Ok(None)) if performing == Some(ref) -> {
      case
        streamed
        |> option.to_result("Missing response")
        |> result.try(stream.finish)
      {
        Error(reason) -> update(agent, Thought(ref, Error(reason)))
        Ok(final) ->
          update(
            Agent(..agent, usage: stream.add(agent.usage, final.usage)),
            Thought(ref, Ok(final.completion)),
          )
      }
    }
    Streaming(ref:, body: Error(reason))
    | Streamed(ref:, chunk: Error(reason)) ->
      update(agent, Thought(ref, Error(reason)))
    // The action was stopped.
    Streaming(..) | Streamed(..) -> #(agent, [])
    Tick(ref:) ->
      case performing == Some(ref) {
        True -> {
          let idle = option.map(agent.idle, fn(ms) { ms + tick })
          let max = settings.limit(agent.settings, "idleMs", 30_000)
          use <- gleam_bool.lazy_guard(option.unwrap(idle, 0) >= max, fn() {
            update(agent, Thought(ref, Error("Provider timed out")))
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
        None -> chat.from_llm(chat, #(ref, result), counter) |> replied(agent)
        Some(Compaction(resume, count, pending)) -> {
          let agent = Agent(..agent, compacting: None)
          case result {
            Ok(llm_chat.Completion(content:, tool_calls: [], ..))
              if content != ""
            -> {
              let compacted = Agent(..agent, omitted: count, summary: content)
              case request(compacted, pending) {
                Ok(req) -> send_request(compacted, resume, req)
                Error(reason) -> failed(agent, resume, reason)
              }
            }
            _ ->
              failed(
                agent,
                resume,
                result.unwrap_error(result, "Invalid summary"),
              )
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
    Ran(ref:, step: code.Returned(result:, state: eyg_state))
      if performing == Some(ref)
    -> {
      let text = case result {
        Ok(text) | Error(text) -> text
      }
      let failures = case result {
        Error(_) -> [text, ..list.take(agent.failures, 2)]
        Ok(_) -> []
      }
      chat.from_evaluation(chat, ref, text, counter)
      |> replied(Agent(..agent, failures:, eyg_state:))
    }
    // Ignore late replies and continuations after the agent was stopped.
    Thought(..) | Ran(..) -> #(agent, [])
  }
}

fn replied(return, agent: Agent) {
  let #(chat, counter, actions) = return
  Agent(..agent, chat:, counter:, performing: None, streamed: None)
  |> queue(actions)
}

fn wait(ref) {
  system.wait(tick) |> system.map(fn(_) { Tick(ref) })
}

fn queue(agent: Agent, actions) {
  let log_keys = case actions {
    [agent.ProcessToolCall(..), ..] -> terminal.log_keys(agent.chat)
    [agent.CompleteAfter(..), ..] -> dict.new()
    [] -> agent.log_keys
  }
  next(Agent(..agent, log_keys:, queue: list.append(agent.queue, actions)))
}

fn next(agent: Agent) -> #(Agent, List(system.Effect(Message))) {
  case agent {
    Agent(performing: None, failures: [a, b, c], ..) if a == b && b == c ->
      stop(agent, "Same error three times")
    Agent(performing: None, queue: [action, ..queue], ..) -> {
      let agent = Agent(..agent, output: 0, queue:)
      case action {
        agent.CompleteAfter(ref:, thread:) -> prepare(agent, ref, thread)
        agent.ProcessToolCall(ref:, source:, ..) ->
          start(
            Agent(..agent, idle: None),
            ref,
            code.run_with_policy(
              agent.session,
              source,
              agent.eyg_state,
              agent.policy_name != "custom",
            )
              |> system.map(Ran(ref, _)),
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

fn failed(agent: Agent, ref, reason) {
  chat.from_llm(agent.chat, #(ref, Error(reason)), agent.counter)
  |> replied(agent)
}

fn byte_limit(agent: Agent) {
  settings.limit(agent.settings, "contextBytes", 96_000)
}

const too_large = "Context too large. Use /clear or shorten the prompt."

fn request(agent: Agent, recent) {
  let messages = case agent.summary {
    "" -> recent
    text -> [
      llm_chat.UserMessage("Earlier conversation summary:\n" <> text, []),
      ..recent
    ]
  }
  let chat = agent.chat
  case
    provider.bounded_request(
      chat.llm,
      chat.context,
      messages,
      byte_limit(agent),
      agent.settings.replay_thinking,
    )
  {
    Ok(#(req, 0)) -> Ok(req)
    _ -> Error(too_large)
  }
}

fn prepare(agent: Agent, ref, thread) {
  let recent = list.drop(thread, agent.omitted)
  let full = request(agent, recent)
  let threshold = byte_limit(agent) * 3 / 4
  let below_threshold = case full {
    Ok(req) -> bit_array.byte_size(req.body) < threshold
    Error(_) -> False
  }
  // Keep the pending input together with the assistant that called its tools.
  let assert chat.Running(run:, ..) = agent.chat.status
  let count = case run.turn.input {
    [llm_chat.ToolResultMessage(..), ..] -> list.length(run.prior) - 1
    _ -> list.length(run.prior)
  }
  use <- gleam_bool.lazy_guard(below_threshold || count <= agent.omitted, fn() {
    case full {
      Ok(req) -> send_request(agent, ref, req)
      Error(reason) -> failed(agent, ref, reason)
    }
  })
  let #(older, pending) = list.split(recent, count - agent.omitted)
  use <- gleam_bool.lazy_guard(
    result.is_error(request(Agent(..agent, summary: ""), pending)),
    fn() { failed(agent, ref, too_large) },
  )
  let transcript =
    agent.summary <> "\n" <> string.join(list.map(older, describe), "\n")
  case summary_request(agent.chat.llm, transcript, threshold) {
    Error(reason) -> failed(agent, ref, reason)
    Ok(req) -> {
      let id = agent.counter
      let compacting = Some(Compaction(ref, count, pending))
      send_request(Agent(..agent, counter: id + 1, compacting:), id, req)
    }
  }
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

fn summary_request(llm, text, max) {
  let prompt =
    "Summarize the conversation for the next assistant. Preserve the user's goal, constraints, progress, relevant files and next steps. Be concise. Do not continue the task."
  let req =
    provider.stream_completion_request(llm, provider.Context(prompt, []), [
      llm_chat.UserMessage(text, []),
    ])
  use <- gleam_bool.guard(bit_array.byte_size(req.body) <= max, Ok(req))
  // Halve the transcript, preserving the original goal and latest progress.
  let keep = string.length(text) / 4
  use <- gleam_bool.guard(keep < 8, Error("Context too small for compaction"))
  let shorter =
    string.slice(text, 0, keep) <> "\n…\n" <> string.slice(text, -keep, keep)
  summary_request(llm, shorter, max)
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
  let fresh = new(current.session, current.eyg_state, current.settings)
  Agent(
    ..fresh,
    counter: current.counter,
    profile: current.profile,
    trusted: current.trusted,
    original: current.original,
    policy_name: current.policy_name,
    chat: chat.Chat(..fresh.chat, llm: current.chat.llm),
  )
}
