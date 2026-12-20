//// A chat with an llm about a box, it lives in memory until its worker or the service stops.
////
//// The chat is Overlay's `overlay/chat`, the worker is the container that performs the actions it asks for.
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

/// Workers are registered under the organisation and box they can access.
pub type Registry =
  reki.Registry(#(String, String, String), Message)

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
  use llm <- result.try(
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
            chat: conversation.new(llm, overlay.box_context(hub)),
            counter: 0,
            streaming: None,
            tasks: dict.new(),
            running: dict.new(),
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

/// Send a message, the chat replies to it from processes of its own.
/// A message sent while the chat is replying steers the reply.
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
/// The results of tool calls are added once every call of the completion has returned.
pub fn messages(registry, organisation, chat_id, offset) {
  call(registry, organisation, chat_id, GetMessages(_, offset), 5000)
}

/// Stop the chat replying, the code of its tool calls is halted.
/// The llm is told the outcome of calls that had not returned is unknown.
pub fn abort(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, Abort, 5000)
}

/// Make the request that failed again.
pub fn retry(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, Retry, 5000)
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
    Send(reply:, message:) ->
      case conversation.prompt(state.chat, message, state.counter) {
        Ok(#(chat, counter, actions)) -> {
          process.send(reply, Ok(Nil))
          actor.continue(perform(Worker(..state, chat:, counter:), actions))
        }
        Error(Nil) -> {
          let reason = box.Invalid(["A message has text"])
          process.send(reply, Error(terminal.BoxError(reason)))
          actor.continue(state)
        }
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
      let chat = conversation.abort(state.chat)
      let state =
        Worker(
          ..state,
          chat:,
          streaming: None,
          tasks: dict.new(),
          running: dict.new(),
        )
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    Retry(reply:) -> {
      let #(chat, counter, actions) =
        conversation.retry(state.chat, state.counter)
      let state = perform(Worker(..state, chat:, counter:), actions)
      process.send(reply, status_of(state))
      actor.continue(state)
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
    Thought(ref:, result:) -> {
      let #(chat, counter, actions) =
        conversation.from_llm(state.chat, #(ref, result), state.counter)
      Worker(..done(state, ref), chat:, counter:, streaming: None)
      |> perform(actions)
      |> actor.continue
    }
    Processed(ref:, text:) -> {
      let #(chat, counter, actions) =
        conversation.from_evaluation(state.chat, ref, text, state.counter)
      Worker(..done(state, ref), chat:, counter:)
      |> perform(actions)
      |> actor.continue
    }
  }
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
