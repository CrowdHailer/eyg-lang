//// A chat with an llm about a box, it lives in memory until its worker or the service stops.
////
//// The chat is Overlay's `overlay/chat`, the worker is the container that performs the actions it asks for,
//// one at a time as the CLI's agent does, see `eyg/cli/tui/agent`.
//// Each completion is streamed and what has arrived of it is in the chat's status.
//// The code of each tool call runs in a new ephemeral terminal of the box,
//// with the box's policy the chat was started with, as the policy is when the call is made.
////
//// A message sent while the chat is replying steers it,
//// the llm is given the message with the results of the tool calls it is waiting for.
//// A follow up is sent once the chat would otherwise stop.
////
//// Stopping a reply stops the process performing it and halts the terminal of its tool call,
//// a reply that failed can be retried.
//// As in the CLI a reply is stopped when an action takes longer than 120s
//// or the code of tool calls fails with the same error three times.

import cloud/access/policy
import cloud/assistance
import cloud/assistance/completion
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/overlay
import cloud/storage
import eyg/analysis/type_/binding/debug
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
/// why the reply failed, if it did, the messages waiting to steer it and to follow up,
/// and why the reply was stopped, until the next message.
pub type Status {
  Status(
    replying: Bool,
    streaming: Option(String),
    failure: Option(String),
    steering: List(String),
    follow_ups: List(String),
    notice: Option(String),
  )
}

pub type Message {
  Send(reply: Subject(Result(Nil, terminal.Error)), message: String)
  FollowUp(reply: Subject(Result(Nil, terminal.Error)), message: String)
  GetStatus(reply: Subject(Status))
  GetMessages(reply: Subject(List(llm.Message(tool.Call))), offset: Int)
  Stop(reply: Subject(Status))
  Retry(reply: Subject(Status))
  /// The code of the tool call with the ref runs in the terminal.
  Attached(ref: Int, terminal: String)
  /// The action with the ref has had all of its time if it is still performed.
  TimeLimit(ref: Int)
  /// The completion asked for with the ref, as far as it has arrived.
  Streamed(ref: Int, completion: llm.Completion(tool.Call))
  Thought(ref: Int, result: Result(llm.Completion(tool.Call), String))
  /// The text the code of the tool call with the ref returned, or why it failed.
  Processed(ref: Int, result: Result(String, String))
}

// The CLI's default `outputChars`, the most of a tool result the llm is given.
const output_chars = 16_000

// The CLI's default `actionSeconds`, in milliseconds.
const action_time = 120_000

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
            chat: conversation.Chat(
              ..conversation.new(llm),
              tool_result_limit: output_chars,
            ),
            counter: 0,
            queue: [],
            performing: None,
            task: None,
            terminal: None,
            streaming: None,
            failures: [],
            notice: None,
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

/// Send a message once the chat would otherwise stop, at once if it is not replying.
pub fn follow_up(registry, organisation, chat_id, message) {
  use result <- result.try(call(
    registry,
    organisation,
    chat_id,
    FollowUp(_, message),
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

/// Stop the chat replying, the code of its tool call is halted.
/// The llm is told the outcome of calls that had not returned is unknown.
pub fn stop(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, Stop, 5000)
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
    // The actions waiting for the one being performed.
    queue: List(agent.TurnAction),
    performing: Option(Int),
    // The process performing the action.
    task: Option(Pid),
    // The terminal running the code of the tool call being performed.
    terminal: Option(String),
    // The text of the completion streamed so far.
    streaming: Option(String),
    // The latest errors of tool calls in a row, newest first, at most three.
    failures: List(String),
    notice: Option(String),
  )
}

pub fn handle(state: Worker, message: Message) {
  let Worker(chat:, counter:, performing:, ..) = state
  case message {
    Send(reply:, message:) -> submit(state, reply, conversation.prompt, message)
    FollowUp(reply:, message:) ->
      submit(state, reply, conversation.follow_up, message)
    GetStatus(reply:) -> {
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    GetMessages(reply:, offset:) -> {
      conversation.messages(chat)
      |> list.reverse
      |> list.drop(offset)
      |> process.send(reply, _)
      actor.continue(state)
    }
    Stop(reply:) -> {
      let state = case chat.status {
        conversation.Ready -> state
        conversation.Running(..) | conversation.Failed(..) ->
          stop_reply(state, "stopped")
      }
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    Retry(reply:) -> {
      let state = conversation.retry(chat, counter) |> submitted(state)
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    Attached(ref:, terminal:) if performing == Some(ref) ->
      actor.continue(Worker(..state, terminal: Some(terminal)))
    // The call was stopped before its terminal was known.
    Attached(terminal:, ..) -> {
      halt(state, terminal)
      actor.continue(state)
    }
    TimeLimit(ref:) if performing == Some(ref) ->
      actor.continue(stop_reply(state, "Action time limit reached"))
    TimeLimit(..) -> actor.continue(state)
    Streamed(ref:, completion:) if performing == Some(ref) ->
      actor.continue(Worker(..state, streaming: Some(completion.content)))
    Thought(ref:, result:) if performing == Some(ref) ->
      conversation.from_llm(chat, #(ref, result), counter)
      |> replied(state)
      |> actor.continue
    Processed(ref:, result:) if performing == Some(ref) -> {
      let text = case result {
        Ok(text) | Error(text) -> text
      }
      let failures = case result {
        Error(_) -> [text, ..list.take(state.failures, 2)]
        Ok(_) -> []
      }
      conversation.from_evaluation(chat, ref, text, counter)
      |> replied(Worker(..state, failures:))
      |> actor.continue
    }
    // Late results of actions that are no longer performed.
    Streamed(..) | Thought(..) | Processed(..) -> actor.continue(state)
  }
}

fn submit(state: Worker, reply, submit, message) {
  let failures = case state.chat.status {
    conversation.Running(..) -> state.failures
    conversation.Ready | conversation.Failed(..) -> []
  }
  case submit(state.chat, message, state.counter) {
    Ok(return) -> {
      process.send(reply, Ok(Nil))
      Worker(..state, failures:, notice: None)
      |> submitted(return, _)
      |> actor.continue
    }
    Error(Nil) -> {
      let reason = box.Invalid(["A message has text"])
      process.send(reply, Error(terminal.BoxError(reason)))
      actor.continue(state)
    }
  }
}

fn status_of(state: Worker) {
  let chat = state.chat
  let #(replying, failure) = case chat.status {
    conversation.Ready -> #(False, None)
    conversation.Running(..) -> #(True, None)
    conversation.Failed(reason:, ..) -> #(False, Some(reason))
  }
  Status(
    replying:,
    streaming: state.streaming,
    failure:,
    steering: conversation.steering(chat),
    follow_ups: conversation.follow_ups(chat),
    notice: state.notice,
  )
}

fn submitted(return, state: Worker) {
  let #(chat, counter, actions) = return
  queue(Worker(..state, chat:, counter:), actions)
}

fn replied(return, state: Worker) {
  Worker(..state, performing: None, task: None, terminal: None, streaming: None)
  |> submitted(return, _)
}

fn queue(state: Worker, actions) {
  next(Worker(..state, queue: list.append(state.queue, actions)))
}

// Perform the next action from a process of the worker, its result is sent back to the worker.
fn next(state: Worker) {
  case state {
    Worker(performing: None, failures: [a, b, c], ..) if a == b && b == c ->
      stop_reply(state, "Same error three times")
    Worker(performing: None, queue: [action, ..queue], ..) -> {
      let #(ref, task) = case action {
        agent.CompleteAfter(ref:, thread:) -> #(
          ref,
          process.spawn(fn() { complete(state, ref, thread) }),
        )
        agent.ProcessToolCall(ref:, source:, ..) -> #(
          ref,
          process.spawn(fn() { process_code(state, ref, source) }),
        )
      }
      process.send_after(state.self, action_time, TimeLimit(ref))
      Worker(..state, queue:, performing: Some(ref), task: Some(task))
    }
    _ -> state
  }
}

// Stop the action being performed and the chat's reply, the queued actions are dropped.
fn stop_reply(state: Worker, reason) {
  case state.task {
    Some(task) -> {
      process.unlink(task)
      process.kill(task)
    }
    None -> Nil
  }
  option.map(state.terminal, halt(state, _))
  Worker(
    ..state,
    chat: conversation.abort(state.chat),
    queue: [],
    performing: None,
    task: None,
    terminal: None,
    streaming: None,
    failures: [],
    notice: Some(reason),
  )
}

fn halt(state: Worker, terminal) {
  let _ = ephemeral.halt(state.terminals, state.context.organisation, terminal)
  Nil
}

fn complete(state: Worker, ref, thread) {
  let Worker(self:, provider:, model:, policy:, context:, hub:, box_id:, ..) =
    state
  let partial = fn(completion) { process.send(self, Streamed(ref, completion)) }
  let result = {
    use llm <- result.try(assistance.llm(context, provider, model))
    // The llm is told what the policy gives as it is now, as is the code of its calls.
    use policy <- result.try(
      policy.load_policy(context, box_id, policy)
      |> result.map_error(box.describe),
    )
    completion.stream(llm, overlay.box_prompt(hub, policy), thread, partial)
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
  let result = case finished {
    Ok(Some(ephemeral.Turn(outcome: Some(result), ..))) -> result
    Ok(_) -> Error("the code did not run")
    Error(reason) -> Error(describe(reason))
  }
  process.send(state.self, Processed(ref, result))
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
