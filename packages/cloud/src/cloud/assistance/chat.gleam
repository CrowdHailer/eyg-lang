//// A chat with an llm about a box, it lives in memory until its worker or the service stops.
////
//// Each chat has a worker that keeps its messages and replies to one message at a time,
//// a message sent while the chat is replying is rejected.
//// The reply is made from a process of the worker, see `cloud/assistance/agent`,
//// the completion is streamed and what has arrived of it is in the chat's status.
////
//// A chat is started with the name of one of the box's policies.
//// Each tool call runs in a new ephemeral terminal of the box with that policy as it is when the call is made,
//// so a change to the policy applies to the next call.

import cloud/access/policy
import cloud/assistance
import cloud/assistance/agent
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/overlay
import cloud/storage
import gleam/erlang/process.{type Pid, type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import ogre/origin
import overlay/llm/chat
import overlay/llm/tool
import reki
import youid/uuid

/// Workers are registered under the organisation and box they can access.
pub type Registry =
  reki.Registry(#(String, String, String), Message)

/// Whether the chat is replying, the text of the completion streamed so far,
/// the terminal of the latest tool call, and why the last reply failed, if it did.
pub type Status {
  Status(
    replying: Bool,
    streaming: Option(String),
    terminal: Option(String),
    failure: Option(String),
  )
}

pub type Message {
  Send(reply: Subject(Result(Nil, terminal.Error)), message: String)
  GetStatus(reply: Subject(Status))
  GetMessages(reply: Subject(List(chat.Message(tool.Call))), offset: Int)
  /// Reply with the text of the llm's last reply once the chat has replied, or why it failed.
  Wait(reply: Subject(Result(String, String)))
  Cancel(reply: Subject(Status))
  Updated(task: Pid, event: agent.Event)
  /// A tool call runs in the terminal.
  Attached(task: Pid, terminal: String)
  Finished(task: Pid, result: Result(Nil, String))
}

/// Start a chat about the box with the model of the organisation's llm provider named `provider`.
/// The code of the llm's tool calls runs with the box's policy named `policy`.
pub fn start(
  registry: Registry,
  terminals: ephemeral.Registry,
  box_id: String,
  provider: String,
  model: String,
  policy: String,
  context: storage.Context,
  hub: origin.Origin,
) -> Result(String, terminal.Error) {
  use _ <- result.try(
    policy.load_policy(context, box_id, policy)
    |> result.map_error(terminal.BoxError),
  )
  use _ <- result.try(
    assistance.llm(context, provider, model)
    |> result.map_error(fn(reason) { terminal.BoxError(box.Invalid([reason])) }),
  )
  let chat_id = uuid.v4_string()
  reki.lookup_or_start(
    registry,
    #(context.organisation, box_id, chat_id),
    fn(_) {
      actor.new_with_initialiser(2000, fn(self) {
        let state =
          Worker(
            self:,
            provider:,
            model:,
            policy:,
            context:,
            hub:,
            box_id:,
            terminals:,
            history: [],
            task: None,
            streaming: None,
            terminal: None,
            failure: None,
            waiting: [],
          )
        Ok(actor.initialised(state) |> actor.returning(self))
      })
      |> actor.on_message(handle)
      |> actor.start
    },
  )
  |> result.map_error(terminal.WorkerNotStarted)
  |> result.replace(chat_id)
}

pub fn list(registry: Registry, organisation, box_id) {
  list.filter_map(reki.to_list(registry), fn(entry) {
    let #(#(org, box, id), _) = entry
    case org == organisation && box == box_id {
      True -> Ok(id)
      False -> Error(Nil)
    }
  })
}

/// Send a message, the chat replies to it from a process of its own.
pub fn send(registry, organisation, chat_id, message) {
  use result <- result.try(call(
    registry,
    organisation,
    chat_id,
    Send(_, message),
    5000,
  ))
  result
}

pub fn status(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, GetStatus, 5000)
}

/// The messages of the chat, oldest first, skipping the first `offset`.
pub fn messages(registry, organisation, chat_id, offset) {
  call(registry, organisation, chat_id, GetMessages(_, offset), 5000)
}

/// The text of the llm's last reply once the chat has replied, waiting up to `timeout` milliseconds.
pub fn wait(registry, organisation, chat_id, timeout) {
  call(registry, organisation, chat_id, Wait, timeout)
}

/// Stop the chat replying, the code running in its terminal is halted.
pub fn cancel(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, Cancel, 5000)
}

fn call(registry: Registry, organisation, chat_id, message, timeout) {
  use worker <- result.try(
    list.find_map(reki.to_list(registry), fn(entry) {
      let #(#(org, _, id), worker) = entry
      case org == organisation && id == chat_id {
        True -> Ok(worker)
        False -> Error(Nil)
      }
    })
    |> result.replace_error(terminal.WorkerMissing),
  )
  let reply = process.new_subject()
  process.send(worker, message(reply))
  process.receive(reply, timeout)
  |> result.replace_error(terminal.WorkerTimeout)
}

pub type Worker {
  Worker(
    self: Subject(Message),
    // The name of the organisation's provider, its key is read for each reply.
    provider: String,
    model: String,
    // The name of the box policy the code of tool calls runs with.
    policy: String,
    context: storage.Context,
    hub: origin.Origin,
    box_id: String,
    terminals: ephemeral.Registry,
    // The messages of the chat, oldest first.
    history: chat.History,
    // The process replying.
    task: Option(Pid),
    // The text of the completion streamed so far.
    streaming: Option(String),
    // The terminal of the latest tool call.
    terminal: Option(String),
    failure: Option(String),
    // Callers waiting for the chat to reply.
    waiting: List(Subject(Result(String, String))),
  )
}

pub fn handle(state: Worker, message: Message) {
  case message {
    Send(reply:, message:) ->
      case state.task {
        Some(_) -> {
          process.send(reply, Error(terminal.Busy))
          actor.continue(state)
        }
        None -> {
          process.send(reply, Ok(Nil))
          let history =
            list.append(state.history, [chat.UserMessage(message, [])])
          actor.continue(reply_to(Worker(..state, history:, failure: None)))
        }
      }
    GetStatus(reply:) -> {
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    GetMessages(reply:, offset:) -> {
      process.send(reply, list.drop(state.history, offset))
      actor.continue(state)
    }
    Wait(reply:) ->
      case state.task {
        Some(_) ->
          actor.continue(Worker(..state, waiting: [reply, ..state.waiting]))
        None -> {
          process.send(reply, outcome(state))
          actor.continue(state)
        }
      }
    Cancel(reply:) -> {
      let state = case state.task {
        Some(pid) -> {
          process.unlink(pid)
          process.kill(pid)
          let Worker(terminals:, context:, terminal:, ..) = state
          case terminal {
            Some(terminal) -> {
              let _ = ephemeral.halt(terminals, context.organisation, terminal)
              Nil
            }
            None -> Nil
          }
          // The llm is told the calls that did not return were cancelled.
          let returned =
            list.map(pending(state.history), fn(call: tool.Call) {
              chat.ToolResultMessage(call.id, "cancelled", [])
            })
          let history = list.append(state.history, returned)
          finish(Worker(..state, history:), Error("cancelled"))
        }
        None -> state
      }
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    // Events from a reply that was cancelled are ignored.
    Updated(task:, event:) ->
      case state.task == Some(task) {
        True -> actor.continue(update(state, event))
        False -> actor.continue(state)
      }
    Attached(task:, terminal:) ->
      case state.task == Some(task) {
        True -> actor.continue(Worker(..state, terminal: Some(terminal)))
        False -> actor.continue(state)
      }
    Finished(task:, result:) ->
      case state.task == Some(task) {
        True -> actor.continue(finish(state, result))
        False -> actor.continue(state)
      }
  }
}

fn update(state: Worker, event) {
  case event {
    agent.Streamed(completion) ->
      Worker(..state, streaming: Some(completion.content))
    agent.Added(message) ->
      Worker(
        ..state,
        history: list.append(state.history, [message]),
        streaming: None,
      )
  }
}

fn status_of(state: Worker) {
  let Worker(task:, streaming:, terminal:, failure:, ..) = state
  Status(replying: option.is_some(task), streaming:, terminal:, failure:)
}

// Reply from a process of the worker, the code of each tool call runs in a new terminal.
fn reply_to(state: Worker) {
  let Worker(self:, provider:, model:, context:, hub:, history:, ..) = state
  let pid =
    process.spawn(fn() {
      let task = process.self()
      let update = fn(event) { process.send(self, Updated(task, event)) }
      let run = fn(code) {
        use terminal <- result.try(attach(state))
        process.send(self, Attached(task, terminal))
        run(state, terminal, code)
      }
      let result = {
        use llm <- result.try(assistance.llm(context, provider, model))
        agent.reply(llm, overlay.box_context(hub), history, run, update)
      }
      process.send(self, Finished(task, result))
    })
  Worker(..state, task: Some(pid))
}

// A terminal with the policy as it is now.
fn attach(state: Worker) {
  let Worker(terminals:, box_id:, policy:, context:, hub:, ..) = state
  {
    use policy <- result.try(
      policy.load_policy(context, box_id, policy)
      |> result.map_error(terminal.BoxError),
    )
    ephemeral.attach(terminals, box_id, context, hub, policy)
  }
  |> result.map_error(agent.describe)
}

// Code can make slow requests.
fn run(state: Worker, terminal, code) {
  let Worker(terminals:, context:, ..) = state
  let organisation = context.organisation
  let finished = {
    use _ <- result.try(ephemeral.submit_code(
      terminals,
      organisation,
      terminal,
      0,
      code,
    ))
    ephemeral.wait(terminals, organisation, terminal, 3_600_000)
  }
  case finished {
    Ok(Some(ephemeral.Turn(outcome: Some(outcome), ..))) -> outcome
    Ok(_) -> Error("the code did not run")
    Error(reason) -> Error(agent.describe(reason))
  }
}

fn finish(state: Worker, result) {
  let failure = case result {
    Ok(Nil) -> None
    Error(reason) -> Some(reason)
  }
  let waiting = state.waiting
  let state =
    Worker(..state, task: None, streaming: None, failure:, waiting: [])
  list.each(waiting, process.send(_, outcome(state)))
  state
}

fn outcome(state: Worker) {
  case state.failure, list.last(state.history) {
    Some(reason), _ -> Error(reason)
    None, Ok(chat.AssistantMessage(text:, ..)) -> Ok(text)
    None, _ -> Error("nothing was sent")
  }
}

// The tool calls of the llm's last completion that have not returned, they return in order.
fn pending(history) {
  let #(returned, rest) =
    list.reverse(history)
    |> list.split_while(fn(message) {
      case message {
        chat.ToolResultMessage(..) -> True
        _ -> False
      }
    })
  case rest {
    [chat.AssistantMessage(tool_calls:, ..), ..] ->
      list.drop(tool_calls, list.length(returned))
    _ -> []
  }
}
