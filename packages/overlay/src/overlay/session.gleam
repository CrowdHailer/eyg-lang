//// A pure session. The host supplies time and interprets each returned action
//// once. The sequence of the start event doubles as a request correlation id.

import gleam/list
import gleam/option.{type Option, None, Some}
import overlay/llm/chat
import overlay/llm/tool

pub type Queue {
  Steering
  FollowUp
}

pub type Outcome {
  Finished
  Failed(String)
  Aborted
  Interrupted
}

pub type Event {
  RunStarted(prompt: String)
  Queued(queue: Queue, text: String)
  Delivered(queue: Queue, text: String)
  TurnStarted
  GenerationFinished(chat.Completion(tool.Call))
  ToolStarted(id: String)
  ToolFinished(id: String, result: tool.Return)
  Stopping(Outcome)
  ToolInterrupted(id: String)
  TurnEnded
  RunEnded(Outcome)
}

/// Position in the durable journal plus an offset within that position.
/// A new durable entry always sorts after even a lost stream tail.
pub type Cursor {
  Cursor(sequence: Int, offset: Int)
}

pub const beginning = Cursor(0, 0)

pub type Entry {
  Entry(sequence: Int, time_ms: Int, event: Event)
}

pub type Item {
  Persistent(Entry)
  Delta(cursor: Cursor, chunk: chat.Completion(tool.Call))
}

pub type SessionState {
  Idle
  Running(run: Run)
}

pub type Run {
  Run(id: Int, turn: Turn)
}

pub type Turn {
  Turn(id: Int, phase: Phase)
}

pub type Phase {
  Generating(partial: chat.Completion(tool.Call))
  Executing(request: Int, current: tool.Call, remaining: List(tool.Call))
}

pub opaque type Session {
  Session(
    state: SessionState,
    steering: List(String),
    follow_up: List(String),
    events: List(Entry),
    stream: List(#(Cursor, chat.Completion(tool.Call))),
    cursor: Cursor,
  )
}

pub fn new() {
  Session(Idle, [], [], [], [], beginning)
}

pub fn state(session: Session) {
  session.state
}

pub fn pending(session: Session, queue) {
  case queue {
    Steering -> session.steering
    FollowUp -> session.follow_up
  }
}

pub fn entries(session: Session, after: Int) {
  list.take(session.events, session.cursor.sequence - after) |> list.reverse
}

/// Deltas are retained only for the live generation. Its final message
/// replaces the partial text, including for clients that missed the stream.
pub fn poll(session: Session, after: Cursor, streaming: Bool) {
  let events = entries(session, after.sequence)
  let deltas = case streaming {
    False -> []
    True ->
      session.stream
      |> list.take_while(fn(pair) {
        let c = pair.0
        c.sequence > after.sequence
        || { c.sequence == after.sequence && c.offset > after.offset }
      })
      |> list.reverse
  }
  #(session.cursor, merge(events, deltas, []))
}

fn merge(
  events: List(Entry),
  deltas: List(#(Cursor, chat.Completion(tool.Call))),
  acc,
) {
  case events, deltas {
    [e, ..rest], [#(c, _), ..] if e.sequence <= c.sequence ->
      merge(rest, deltas, [Persistent(e), ..acc])
    _, [#(c, chunk), ..rest] -> merge(events, rest, [Delta(c, chunk), ..acc])
    _, [] ->
      list.reverse(
        list.fold(events, acc, fn(acc, e) { [Persistent(e), ..acc] }),
      )
  }
}

pub fn history(session: Session) -> chat.History {
  list.fold(session.events, [], fn(messages, entry) {
    case entry.event {
      RunStarted(text) | Delivered(_, text) -> [
        chat.UserMessage(text, []),
        ..messages
      ]
      GenerationFinished(completion) -> [
        chat.from_completion(completion),
        ..messages
      ]
      ToolInterrupted(id) -> [
        chat.ToolResultMessage(id, "Interrupted; outcome unknown", []),
        ..messages
      ]
      ToolFinished(id, result) -> [
        chat.ToolResultMessage(id, result.text, result.images),
        ..messages
      ]
      _ -> messages
    }
  })
}

pub type Message {
  Prompt(String)
  Enqueue(Queue, String)
  Chunk(Int, chat.Completion(tool.Call))
  Completed(Int, Result(chat.Completion(tool.Call), String))
  Returned(Int, tool.Return)
  Abort
  Recover
}

pub type Action {
  Fetch(turn: Int)
  Execute(request: Int, call: tool.Call)
}

fn record(s: Session, now, event) {
  let n = s.cursor.sequence + 1
  Session(..s, events: [Entry(n, now, event), ..s.events], cursor: Cursor(n, 0))
}

fn ask(s: Session, now, run) {
  let s = record(s, now, TurnStarted)
  let id = s.cursor.sequence
  let state = Running(Run(run, Turn(id, Generating(chat.fresh()))))
  #(Session(..s, state:), Some(Fetch(id)))
}

fn tools(s, now, run: Run, calls: List(tool.Call)) {
  case calls {
    [call, ..remaining] -> {
      let s = record(s, now, ToolStarted(call.id))
      let request = s.cursor.sequence
      let turn = Turn(run.turn.id, Executing(request, call, remaining))
      #(
        Session(..s, state: Running(Run(run.id, turn))),
        Some(Execute(request, call)),
      )
    }
    [] -> boundary(s, now, run.id, True)
  }
}

fn boundary(s: Session, now, run, needs_reply) {
  let s = record(s, now, TurnEnded)
  case s.steering, needs_reply, s.follow_up {
    [text, ..rest], _, _ ->
      Session(..s, steering: rest)
      |> record(now, Delivered(Steering, text))
      |> ask(now, run)
    [], True, _ -> ask(s, now, run)
    [], False, [text, ..rest] ->
      Session(..s, follow_up: rest)
      |> record(now, Delivered(FollowUp, text))
      |> ask(now, run)
    [], False, [] -> #(
      record(Session(..s, state: Idle), now, RunEnded(Finished)),
      None,
    )
  }
}

fn stop(s: Session, now, phase, outcome) {
  let s = record(s, now, Stopping(outcome))
  // Close every outstanding tool id for providers requiring paired results.
  // Never retry potentially non-idempotent external effects.
  let s = case phase {
    Generating(_) -> s
    Executing(_, current, remaining) ->
      list.fold([current, ..remaining], s, fn(s, call) {
        record(s, now, ToolInterrupted(call.id))
      })
  }
  let s = Session(..s, state: Idle, stream: [], steering: [], follow_up: [])
  #(s |> record(now, TurnEnded) |> record(now, RunEnded(outcome)), None)
}

/// Stale async replies are harmless, including after abort followed by a new run.
pub fn update(
  s: Session,
  message: Message,
  now: Int,
) -> #(Session, Option(Action)) {
  case s.state, message {
    Idle, Prompt(text) -> {
      let s = record(s, now, RunStarted(text))
      ask(s, now, s.cursor.sequence)
    }
    Running(_), Enqueue(q, text) -> {
      let items = list.append(pending(s, q), [text])
      let s = case q {
        Steering -> Session(..s, steering: items)
        FollowUp -> Session(..s, follow_up: items)
      }
      #(record(s, now, Queued(q, text)), None)
    }
    Running(Run(run, Turn(id, Generating(partial)))), Chunk(key, chunk)
      if id == key
    -> {
      let cursor = Cursor(s.cursor.sequence, s.cursor.offset + 1)
      let phase = Generating(chat.append_chunks(partial, [chunk]))
      let state = Running(Run(run, Turn(id, phase)))
      #(
        Session(..s, state:, stream: [#(cursor, chunk), ..s.stream], cursor:),
        None,
      )
    }
    Running(Run(_, Turn(id, Generating(_) as phase)) as run),
      Completed(key, result)
      if id == key
    ->
      case result {
        Error(reason) -> stop(s, now, phase, Failed(reason))
        Ok(completion) -> {
          let s =
            record(
              Session(..s, stream: []),
              now,
              GenerationFinished(completion),
            )
          case completion.tool_calls {
            [] -> boundary(s, now, run.id, False)
            calls -> tools(s, now, run, calls)
          }
        }
      }
    Running(Run(_, Turn(_, Executing(id, current, remaining))) as run),
      Returned(key, result)
      if id == key
    ->
      record(s, now, ToolFinished(current.id, result))
      |> tools(now, run, remaining)
    Running(run), Abort -> stop(s, now, run.turn.phase, Aborted)
    Running(run), Recover -> stop(s, now, run.turn.phase, Interrupted)
    _, _ -> #(s, None)
  }
}
