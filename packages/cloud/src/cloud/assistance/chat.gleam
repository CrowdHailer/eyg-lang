//// A chat with an llm about a box, its events are recorded, see `cloud/storage/data/chats`.
////
//// Each chat has a worker that keeps its messages and replies to one message at a time,
//// a message sent while the chat is replying is rejected.
//// The worker is the only writer of the chat's events, and is started from them when the chat is used.
//// A reply that had not finished when the service stopped is continued,
//// tool calls that had not returned are not run again.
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
import cloud/storage/data/chats
import gleam/erlang/process.{type Pid, type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import gleam/string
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
  let started = chats.Started(box_id:, provider:, model:, policy:)
  use row <- result.try(
    storage.append_chat_event(context, started, chat_id, None)
    |> result.map_error(terminal.DatabaseError),
  )
  let events = [#(row.seq, started)]
  start_worker(registry, terminals, context, hub, chat_id, box_id, events)
  |> result.replace(chat_id)
}

/// The chats started in the box, the most recently started first.
pub fn list(context, box_id) {
  storage.box_chats(context, box_id) |> result.map_error(terminal.DatabaseError)
}

/// Send a message, the chat replies to it from a process of its own.
pub fn send(registry, terminals, context, hub, chat_id, message) {
  let message = Send(_, message)
  use result <- result.try(call(
    registry,
    terminals,
    context,
    hub,
    chat_id,
    message,
    5000,
  ))
  result
}

pub fn status(registry, terminals, context, hub, chat_id) {
  call(registry, terminals, context, hub, chat_id, GetStatus, 5000)
}

/// The messages of the chat, oldest first, skipping the first `offset`.
pub fn messages(registry, terminals, context, hub, chat_id, offset) {
  let message = GetMessages(_, offset)
  call(registry, terminals, context, hub, chat_id, message, 5000)
}

/// The text of the llm's last reply once the chat has replied, waiting up to `timeout` milliseconds.
pub fn wait(registry, terminals, context, hub, chat_id, timeout) {
  call(registry, terminals, context, hub, chat_id, Wait, timeout)
}

/// Stop the chat replying, the code running in its terminal is halted.
pub fn cancel(registry, terminals, context, hub, chat_id) {
  call(registry, terminals, context, hub, chat_id, Cancel, 5000)
}

fn call(registry, terminals, context, hub, chat_id, message, timeout) {
  use worker <- result.try(worker(registry, terminals, context, hub, chat_id))
  let reply = process.new_subject()
  process.send(worker, message(reply))
  process.receive(reply, timeout)
  |> result.replace_error(terminal.WorkerTimeout)
}

// The running worker of the chat, or one started from the chat's events.
fn worker(
  registry: Registry,
  terminals,
  context: storage.Context,
  hub,
  chat_id,
) {
  let running =
    list.find_map(reki.to_list(registry), fn(entry) {
      let #(#(org, _, id), worker) = entry
      case org == context.organisation && id == chat_id {
        True -> Ok(worker)
        False -> Error(Nil)
      }
    })
  case running {
    Ok(worker) -> Ok(worker)
    Error(Nil) -> {
      use events <- result.try(
        storage.chat_history(context, chat_id)
        |> result.map_error(terminal.DatabaseError),
      )
      case events {
        [#(_, chats.Started(box_id:, ..)), ..] ->
          start_worker(
            registry,
            terminals,
            context,
            hub,
            chat_id,
            box_id,
            events,
          )
        _ -> Error(terminal.WorkerMissing)
      }
    }
  }
}

// The events are those of the chat, from when it started.
fn start_worker(
  registry: Registry,
  terminals,
  context: storage.Context,
  hub,
  chat_id,
  box_id,
  events: List(#(Int, chats.Event)),
) {
  reki.lookup_or_start(
    registry,
    #(context.organisation, box_id, chat_id),
    fn(_) {
      actor.new_with_initialiser(2000, fn(self) {
        let state =
          Worker(
            self:,
            id: chat_id,
            // Set by applying the event the chat started with.
            provider: "",
            model: "",
            policy: "",
            context:,
            hub:,
            box_id:,
            terminals:,
            history: [],
            sequence: 0,
            task: None,
            streaming: None,
            terminal: None,
            failure: None,
            waiting: [],
          )
        let state =
          list.fold(events, state, fn(state, entry) {
            apply(Worker(..state, sequence: entry.0), entry.1)
          })
        case resume(state, events) {
          Ok(state) -> Ok(actor.initialised(state) |> actor.returning(self))
          Error(reason) -> Error(string.inspect(reason))
        }
      })
      |> actor.on_message(handle)
      |> actor.start
    },
  )
  |> result.map_error(terminal.WorkerNotStarted)
}

// A reply that had not finished is continued, the llm is told calls that had not returned were stopped.
fn resume(state: Worker, events) {
  case list.last(events) {
    Ok(#(_, chats.Sent(..)))
    | Ok(#(_, chats.Returned(..)))
    | Ok(#(_, chats.Replied(chat.Completion(tool_calls: [_, ..], ..)))) -> {
      let returned =
        list.map(pending(state.history), fn(call: tool.Call) {
          chats.Returned(
            call.id,
            "the service stopped before the call returned",
          )
        })
      record(state, returned) |> result.map(reply_to)
    }
    _ -> Ok(state)
  }
}

pub type Worker {
  Worker(
    self: Subject(Message),
    id: String,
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
    // The sequence of the chat's last event.
    sequence: Int,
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
        None ->
          case record(state, [chats.Sent(message)]) {
            Ok(state) -> {
              process.send(reply, Ok(Nil))
              actor.continue(reply_to(state))
            }
            Error(reason) -> {
              process.send(reply, Error(terminal.DatabaseError(reason)))
              actor.continue(state)
            }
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
    Cancel(reply:) ->
      case state.task {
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
              chats.Returned(call.id, "cancelled")
            })
          use state <- recorded(state, list.append(returned, [chats.Cancelled]))
          let state = finish(state)
          process.send(reply, status_of(state))
          actor.continue(state)
        }
        None -> {
          process.send(reply, status_of(state))
          actor.continue(state)
        }
      }
    // Events from a reply that was cancelled are ignored.
    Updated(task:, event:) ->
      case state.task == Some(task), event {
        True, agent.Streamed(completion) ->
          actor.continue(Worker(..state, streaming: Some(completion.content)))
        True, agent.Added(message) -> {
          use state <- recorded(state, [event_of(message)])
          actor.continue(state)
        }
        False, _ -> actor.continue(state)
      }
    Attached(task:, terminal:) ->
      case state.task == Some(task) {
        True -> actor.continue(Worker(..state, terminal: Some(terminal)))
        False -> actor.continue(state)
      }
    Finished(task:, result:) ->
      case state.task == Some(task), result {
        True, Ok(Nil) -> actor.continue(finish(state))
        True, Error(reason) -> {
          use state <- recorded(state, [chats.Failed(reason)])
          actor.continue(finish(state))
        }
        False, _ -> actor.continue(state)
      }
  }
}

// Each event is recorded after the one before, the worker is the only writer of the chat.
fn record(state: Worker, events) {
  case events {
    [] -> Ok(state)
    [event, ..events] -> {
      use row <- result.try(storage.append_chat_event(
        state.context,
        event,
        state.id,
        Some(state.sequence),
      ))
      record(apply(Worker(..state, sequence: row.seq), event), events)
    }
  }
}

// The worker stops if the events cannot be recorded, it is started again from those that were.
fn recorded(state, events, then) {
  case record(state, events) {
    Ok(state) -> then(state)
    Error(reason) -> actor.stop_abnormal(string.inspect(reason))
  }
}

fn apply(state: Worker, event) {
  let add = fn(message) {
    Worker(..state, history: list.append(state.history, [message]))
  }
  case event {
    chats.Started(provider:, model:, policy:, ..) ->
      Worker(..state, provider:, model:, policy:)
    chats.Sent(message:) ->
      Worker(..add(chat.UserMessage(message, [])), failure: None)
    chats.Replied(completion:) ->
      Worker(..add(chat.from_completion(completion)), streaming: None)
    chats.Returned(call:, text:) -> add(chat.ToolResultMessage(call, text, []))
    chats.Failed(reason:) -> Worker(..state, failure: Some(reason))
    chats.Cancelled -> Worker(..state, failure: Some("cancelled"))
  }
}

fn event_of(message) {
  case message {
    chat.UserMessage(text, _) -> chats.Sent(text)
    chat.AssistantMessage(thinking:, text:, tool_calls:) ->
      chats.Replied(chat.Completion(thinking:, content: text, tool_calls:))
    chat.ToolResultMessage(tool_call_id:, text:, ..) ->
      chats.Returned(tool_call_id, text)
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

fn finish(state: Worker) {
  let waiting = state.waiting
  let state = Worker(..state, task: None, streaming: None, waiting: [])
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
