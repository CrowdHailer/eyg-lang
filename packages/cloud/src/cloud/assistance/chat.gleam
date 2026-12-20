//// A chat with an llm about a box, its events are recorded, see `cloud/storage/data/chats`.
////
//// The chat is Overlay's `overlay/chat`, the worker is the container that performs the actions it asks for.
//// The events are what was given to Overlay's chat,
//// the worker is the only writer of them and is started from them when the chat is used.
//// A reply that had not finished when the service stopped is continued,
//// the llm is told the code of a tool call that had not returned was stopped, it is not run again.
//// Each completion is streamed and what has arrived of it is in the chat's status.
//// The code of each tool call runs in a new ephemeral terminal of the box,
//// with the box's policy the chat was started with, as the policy is when the call is made.
//// Each action is performed by a process of the worker, so the tool calls of a completion run at the same time.
////
//// A message sent while the chat is replying steers it,
//// the llm is given the message with the results of the tool calls it is waiting for.
////
//// Aborting a reply stops the processes performing it and halts the terminals of its tool calls,
//// a reply that failed can be retried.

import cloud/access/policy
import cloud/assistance
import cloud/assistance/completion
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/overlay
import cloud/storage
import cloud/storage/data/chats
import eyg/analysis/type_/binding/debug
import gleam/dict.{type Dict}
import gleam/erlang/process.{type Pid, type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import gleam/string
import ogre/origin
import overlay/agent
import overlay/chat as conversation
import overlay/llm/chat as llm
import overlay/llm/tool
import reki
import youid/uuid

/// Workers are registered under the organisation they belong to.
pub type Registry =
  reki.Registry(#(String, String), Message)

/// Whether the chat is replying, the text of the completion streamed so far,
/// and why the reply failed, if it did.
pub type Status {
  Status(replying: Bool, streaming: Option(String), failure: Option(String))
}

pub type Message {
  Send(reply: Subject(Result(Nil, terminal.Error)), message: String)
  GetStatus(reply: Subject(Status))
  GetMessages(reply: Subject(List(llm.Message(tool.Call))), offset: Int)
  Abort(reply: Subject(Status))
  Retry(reply: Subject(Status))
  /// The code of the tool call with the ref runs in the terminal.
  Attached(ref: Int, terminal: String)
  /// The completion asked for with the ref, as far as it has arrived.
  Streamed(ref: Int, completion: llm.Completion(tool.Call))
  Thought(ref: Int, result: Result(llm.Completion(tool.Call), String))
  /// The text the code of the tool call with the ref returned.
  Processed(ref: Int, text: String)
}

/// Start a chat about the box with the model of the organisation's llm provider named `provider`.
/// The code of the llm's tool calls runs with the box's policy named `policy`.
pub fn start(
  box_id: String,
  provider: String,
  model: String,
  policy: String,
  context: storage.Context,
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
  storage.append_chat_event(context, started, chat_id, None)
  |> result.map_error(terminal.DatabaseError)
  |> result.replace(chat_id)
}

/// The chats started in the box, the most recently started first.
pub fn list(context, box_id) {
  storage.box_chats(context, box_id) |> result.map_error(terminal.DatabaseError)
}

/// The workers of chats and what a worker needs to start, it is started when its chat is used.
pub type Chats {
  Chats(workers: Registry, terminals: ephemeral.Registry, hub: origin.Origin)
}

/// Send a message, the chat replies to it from processes of its own.
/// A message sent while the chat is replying steers the reply.
pub fn send(chats, context, chat_id, message) {
  use result <- result.try(call(chats, context, chat_id, Send(_, message)))
  result
}

pub fn status(chats, context, chat_id) {
  call(chats, context, chat_id, GetStatus)
}

/// The messages of the chat, oldest first, skipping the first `offset`.
/// The results of tool calls are added once every call of the completion has returned.
pub fn messages(chats, context, chat_id, offset) {
  call(chats, context, chat_id, GetMessages(_, offset))
}

/// Stop the chat replying, the code of its tool calls is halted.
/// The llm is told the outcome of calls that had not returned is unknown.
pub fn abort(chats, context, chat_id) {
  call(chats, context, chat_id, Abort)
}

/// Make the request that failed again.
pub fn retry(chats, context, chat_id) {
  call(chats, context, chat_id, Retry)
}

fn call(chats, context, chat_id, message) {
  use worker <- result.try(worker(chats, context, chat_id))
  let reply = process.new_subject()
  process.send(worker, message(reply))
  process.receive(reply, 5000)
  |> result.replace_error(terminal.WorkerTimeout)
}

// The running worker of the chat, or one started from the chat's events.
fn worker(chats: Chats, context: storage.Context, chat_id: String) {
  let Chats(workers:, terminals:, hub:) = chats
  let key = #(context.organisation, chat_id)
  case reki.lookup(workers, key) {
    Some(worker) -> Ok(worker)
    None -> {
      use events <- result.try(
        storage.chat_history(context, chat_id)
        |> result.map_error(terminal.DatabaseError),
      )
      case events {
        [
          #(sequence, chats.Started(box_id:, provider:, model:, policy:)),
          ..rest
        ] ->
          reki.lookup_or_start(workers, key, fn(_) {
            actor.new_with_initialiser(2000, fn(self) {
              use llm <- result.try(assistance.llm(context, provider, model))
              let state =
                Worker(
                  self:,
                  id: chat_id,
                  sequence:,
                  provider:,
                  model:,
                  policy:,
                  context:,
                  hub:,
                  box_id:,
                  terminals:,
                  chat: conversation.new(llm, overlay.box_context(hub)),
                  counter: 0,
                  streaming: None,
                  tasks: dict.new(),
                  running: dict.new(),
                )
              let state =
                list.fold(rest, state, fn(state, entry) {
                  let #(sequence, event) = entry
                  apply(Worker(..state, sequence:), event).0
                })
              case resume(state) {
                Ok(state) ->
                  Ok(actor.initialised(state) |> actor.returning(self))
                Error(reason) -> Error(string.inspect(reason))
              }
            })
            |> actor.on_message(handle)
            |> actor.start
          })
          |> result.map_error(terminal.WorkerNotStarted)
        _ -> Error(terminal.WorkerMissing)
      }
    }
  }
}

// A reply that had not finished is continued.
// The completion that was asked for is asked for again,
// the llm is told the code of tool calls that had not returned was stopped.
fn resume(state: Worker) {
  case state.chat.status {
    conversation.Running(run:, ..) ->
      case run.turn.status {
        agent.Thinking(ref:) -> {
          let thread = list.reverse(agent.run_messages(run))
          Ok(perform(state, [agent.CompleteAfter(ref:, thread:)]))
        }
        agent.Working(calls:, ..) ->
          list.try_fold(calls, state, fn(state, call) {
            case call.execution {
              agent.Processing(ref:) -> {
                let text = "the service stopped before the call returned"
                use #(state, actions) <- result.map(record(
                  state,
                  chats.Processed(ref:, text:),
                ))
                perform(state, actions)
              }
              agent.Finished(_) -> Ok(state)
            }
          })
      }
    conversation.Ready | conversation.Failed(..) -> Ok(state)
  }
}

pub type Worker {
  Worker(
    self: Subject(Message),
    id: String,
    // The sequence of the chat's last event.
    sequence: Int,
    // The name of the organisation's provider, its key is read for each completion.
    provider: String,
    model: String,
    // The name of the box policy the code of tool calls runs with.
    policy: String,
    context: storage.Context,
    hub: origin.Origin,
    box_id: String,
    terminals: ephemeral.Registry,
    chat: conversation.Chat,
    // Makes the refs of the chat's actions, see `overlay/agent`.
    counter: Int,
    // The text of the completion streamed so far.
    streaming: Option(String),
    // The processes performing the chat's actions, by ref.
    tasks: Dict(Int, Pid),
    // The terminals running the code of tool calls, by ref.
    running: Dict(Int, String),
  )
}

pub fn handle(state: Worker, message: Message) {
  case message {
    Send(reply:, message: "") -> {
      let reason = box.Invalid(["A message has text"])
      process.send(reply, Error(terminal.BoxError(reason)))
      actor.continue(state)
    }
    Send(reply:, message:) -> {
      use state <- recorded(state, chats.Prompted(message))
      process.send(reply, Ok(Nil))
      actor.continue(state)
    }
    GetStatus(reply:) -> {
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    GetMessages(reply:, offset:) -> {
      conversation.messages(state.chat)
      |> list.reverse
      |> list.drop(offset)
      |> process.send(reply, _)
      actor.continue(state)
    }
    Abort(reply:) -> {
      dict.each(state.tasks, fn(_ref, pid) {
        process.unlink(pid)
        process.kill(pid)
      })
      dict.each(state.running, fn(_ref, terminal) { halt(state, terminal) })
      let state =
        Worker(..state, streaming: None, tasks: dict.new(), running: dict.new())
      let finish = fn(state) {
        process.send(reply, status_of(state))
        actor.continue(state)
      }
      case state.chat.status {
        conversation.Running(..) | conversation.Failed(..) -> {
          use state <- recorded(state, chats.Aborted)
          finish(state)
        }
        conversation.Ready -> finish(state)
      }
    }
    Retry(reply:) -> {
      let finish = fn(state) {
        process.send(reply, status_of(state))
        actor.continue(state)
      }
      case state.chat.status {
        conversation.Failed(..) -> {
          use state <- recorded(state, chats.Retried)
          finish(state)
        }
        conversation.Ready | conversation.Running(..) -> finish(state)
      }
    }
    Attached(ref:, terminal:) ->
      case dict.has_key(state.tasks, ref) {
        True ->
          actor.continue(
            Worker(..state, running: dict.insert(state.running, ref, terminal)),
          )
        // The call was aborted before its terminal was known.
        False -> {
          halt(state, terminal)
          actor.continue(state)
        }
      }
    Streamed(ref:, completion:) ->
      case dict.has_key(state.tasks, ref) {
        True ->
          actor.continue(Worker(..state, streaming: Some(completion.content)))
        False -> actor.continue(state)
      }
    // Results of actions that were aborted are ignored.
    Thought(ref:, result:) ->
      case dict.has_key(state.tasks, ref) {
        True -> {
          let state = Worker(..done(state, ref), streaming: None)
          use state <- recorded(state, chats.Thought(ref:, result:))
          actor.continue(state)
        }
        False -> actor.continue(state)
      }
    Processed(ref:, text:) ->
      case dict.has_key(state.tasks, ref) {
        True -> {
          use state <- recorded(done(state, ref), chats.Processed(ref:, text:))
          actor.continue(state)
        }
        False -> actor.continue(state)
      }
  }
}

// Record the event and perform the actions the chat asks for once it is given the event.
fn record(state: Worker, event) {
  use row <- result.map(storage.append_chat_event(
    state.context,
    event,
    state.id,
    Some(state.sequence),
  ))
  apply(Worker(..state, sequence: row.seq), event)
}

// The worker stops if the event cannot be recorded, it is started again from those that were.
fn recorded(state, event, then) {
  case record(state, event) {
    Ok(#(state, actions)) -> then(perform(state, actions))
    Error(reason) -> actor.stop_abnormal(string.inspect(reason))
  }
}

// Give the event to Overlay's chat, the actions it asks for are returned.
fn apply(state: Worker, event) {
  let Worker(chat:, counter:, ..) = state
  let #(chat, counter, actions) = case event {
    // A chat starts once.
    chats.Started(..) -> #(chat, counter, [])
    chats.Prompted(message:) ->
      conversation.prompt(chat, message, counter)
      |> result.unwrap(#(chat, counter, []))
    chats.Thought(ref:, result:) ->
      conversation.from_llm(chat, #(ref, result), counter)
    chats.Processed(ref:, text:) ->
      conversation.from_evaluation(chat, ref, text, counter)
    chats.Aborted -> #(conversation.abort(chat), counter, [])
    chats.Retried -> conversation.retry(chat, counter)
  }
  #(Worker(..state, chat:, counter:), actions)
}

fn status_of(state: Worker) {
  let #(replying, failure) = case state.chat.status {
    conversation.Ready -> #(False, None)
    conversation.Running(..) -> #(True, None)
    conversation.Failed(reason:, ..) -> #(False, Some(reason))
  }
  Status(replying:, streaming: state.streaming, failure:)
}

// Perform each action from a process of the worker, its result is sent back to the worker.
fn perform(state: Worker, actions) {
  list.fold(actions, state, fn(state, action) {
    let #(ref, pid) = case action {
      agent.CompleteAfter(ref:, thread:) -> #(
        ref,
        process.spawn(fn() { complete(state, ref, thread) }),
      )
      agent.ProcessToolCall(ref:, source:, ..) -> #(
        ref,
        process.spawn(fn() { process_code(state, ref, source) }),
      )
    }
    Worker(..state, tasks: dict.insert(state.tasks, ref, pid))
  })
}

// The action with the ref has been performed.
fn done(state: Worker, ref) {
  Worker(
    ..state,
    tasks: dict.delete(state.tasks, ref),
    running: dict.delete(state.running, ref),
  )
}

fn halt(state: Worker, terminal) {
  let _ = ephemeral.halt(state.terminals, state.context.organisation, terminal)
  Nil
}

fn complete(state: Worker, ref, thread) {
  let Worker(self:, provider:, model:, context:, chat:, ..) = state
  let partial = fn(completion) { process.send(self, Streamed(ref, completion)) }
  let result = {
    use llm <- result.try(assistance.llm(context, provider, model))
    completion.stream(llm, chat.context, thread, partial)
  }
  process.send(self, Thought(ref, result))
}

// The code runs in a new terminal with the policy as it is now, code can make slow requests.
fn process_code(state: Worker, ref, code) {
  let Worker(terminals:, box_id:, policy:, context:, hub:, ..) = state
  let organisation = context.organisation
  let finished = {
    use policy <- result.try(
      policy.load_policy(context, box_id, policy)
      |> result.map_error(terminal.BoxError),
    )
    use terminal <- result.try(ephemeral.attach(
      terminals,
      box_id,
      context,
      hub,
      policy,
    ))
    process.send(state.self, Attached(ref, terminal))
    use _ <- result.try(ephemeral.submit_code(
      terminals,
      organisation,
      terminal,
      0,
      code,
    ))
    ephemeral.wait(terminals, organisation, terminal, 3_600_000)
  }
  let text = case finished {
    Ok(Some(ephemeral.Turn(outcome: Some(Ok(text)), ..)))
    | Ok(Some(ephemeral.Turn(outcome: Some(Error(text)), ..))) -> text
    Ok(_) -> "the code did not run"
    Error(reason) -> describe(reason)
  }
  process.send(state.self, Processed(ref, text))
}

/// Why code could not run in a terminal, as told to the llm.
fn describe(reason: terminal.Error) -> String {
  case reason {
    terminal.BoxError(reason) -> box.describe(reason)
    terminal.SyntaxError(reason) -> reason
    terminal.TypeErrors(errors) ->
      list.map(errors, fn(error) { debug.render_reason(error.1) })
      |> string.join("\n")
    reason -> string.inspect(reason)
  }
}
