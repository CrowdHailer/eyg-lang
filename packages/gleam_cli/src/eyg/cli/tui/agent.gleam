//// Chat with the overlay agent in the TUI.
//// The agent uses the same configuration and effect policy as `eyg overlay`.
//// Actions of the chat are performed one at a time, so the agent's programs never run at the same time.
//// What the code of a tool call writes is shown under the call as it is written, the agent is given the value it returns.
//// Each completion is streamed, the reply so far is shown while the llm writes it.

import eyg/cli/overlay
import eyg/cli/tui/code
import gleam/dict.{type Dict}
import gleam/http/request
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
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
    counter: Int,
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

pub type Message {
  /// The response of the provider has arrived, its body is the completion streamed.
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
) -> Agent {
  let chat = chat.new(session.llm, session.provider_context)
  Agent(
    session:,
    chat:,
    counter: 0,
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

pub fn key(
  agent: Agent,
  key: String,
) -> #(Agent, List(system.Effect(Message))) {
  let Agent(chat:, counter:, draft:, scroll:, ..) = agent
  case key {
    // A message sent while the agent is working steers it.
    "enter" -> send(agent, chat.prompt)
    // A follow up is sent when the agent would otherwise stop.
    "tab" -> send(agent, chat.follow_up)
    "esc" ->
      case chat.status {
        chat.Ready -> #(agent, [])
        chat.Running(..) | chat.Failed(..) -> {
          let chat = chat.abort(chat)
          let notice = Some("stopped")
          #(
            Agent(
              ..agent,
              chat:,
              queue: [],
              log_keys: dict.new(),
              performing: None,
              streamed: None,
              notice:,
            ),
            [],
          )
        }
      }
    "ctrl+r" -> {
      let #(chat, counter, actions) = chat.retry(chat, counter)
      queue(Agent(..agent, chat:, counter:), actions)
    }
    "pageup" -> #(Agent(..agent, scroll: scroll + 10), [])
    "pagedown" -> #(Agent(..agent, scroll: int.max(0, scroll - 10)), [])
    _ ->
      case textarea.key(draft, key) {
        Ok(draft) -> #(Agent(..agent, draft:), [])
        Error(Nil) -> #(agent, [])
      }
  }
}

fn send(agent: Agent, submit) {
  let Agent(chat:, counter:, draft:, ..) = agent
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
    Streaming(ref:, body: Ok(body)) if performing == Some(ref) -> {
      let streamed = Some(stream.new(chat.llm.provider))
      #(Agent(..agent, streamed:), [read(ref, body)])
    }
    Streamed(ref:, chunk: Ok(Some(#(chunk, rest)))) if performing == Some(ref) -> {
      let streamed = option.map(streamed, stream.push(_, chunk))
      #(Agent(..agent, streamed:), [read(ref, rest)])
    }
    Streamed(ref:, chunk: Ok(None)) if performing == Some(ref) -> {
      let result = case streamed {
        Some(stream) -> Ok(stream.completion)
        None -> Error("The reply ended before it started")
      }
      update(agent, Thought(ref, result))
    }
    Streaming(ref:, body: Error(reason))
    | Streamed(ref:, chunk: Error(reason)) ->
      update(agent, Thought(ref, Error(reason)))
    // The action was stopped.
    Streaming(..) | Streamed(..) -> #(agent, [])
    Tick(ref:) ->
      case performing == Some(ref) {
        True -> #(Agent(..agent, ticks: ticks + 1), [wait(ref)])
        False -> #(agent, [])
      }
    Thought(ref:, result:) if performing == Some(ref) ->
      chat.from_llm(chat, #(ref, result), counter)
      |> replied(agent)
    Ran(ref:, step: code.Wrote(text:, next:)) if performing == Some(ref) -> {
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
      chat.from_evaluation(chat, ref, text, counter)
      |> replied(Agent(..agent, eyg_state:))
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
    Agent(performing: None, queue: [action, ..queue], ..) -> {
      let #(ref, effect) = case action {
        agent.CompleteAfter(ref:, thread:) -> #(
          ref,
          complete(agent.chat, thread) |> system.map(Streaming(ref, _)),
        )
        agent.ProcessToolCall(ref:, source:, ..) -> #(
          ref,
          code.run(agent.session, source, agent.eyg_state)
            |> system.map(Ran(ref, _)),
        )
      }
      #(
        Agent(..agent, queue:, performing: Some(ref), streamed: None, ticks: 0),
        [
          effect,
          wait(ref),
        ],
      )
    }
    _ -> #(agent, [])
  }
}

// The response of the provider, its body is read as it arrives.
fn complete(chat: chat.Chat, thread) {
  let request =
    provider.stream_completion_request(chat.llm, chat.context, thread)
  use response <- system.map(system.fetch_stream(request))
  case response {
    Ok(response) ->
      stream.check_status(response.status) |> result.replace(response.body)
    Error(reason) ->
      Error(
        "request to "
        <> uri.to_string(request.to_uri(request))
        <> " failed: "
        <> effect.describe_fetch_error(reason),
      )
  }
}

fn read(ref, body) {
  use chunk <- system.map(system.read_chunk(body))
  Streamed(
    ref,
    result.map_error(chunk, fn(reason) {
      "reading the reply failed: " <> effect.describe_fetch_error(reason)
    }),
  )
}
