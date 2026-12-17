//// Version 1 Langfuse event-create bodies. Supply a unique trace id per run.
//// Keep the original bodies locally: remote observability may redact payloads.

import gleam/dynamic/decode as d
import gleam/int
import gleam/json as j
import gleam/list
import gleam/result
import gleam/time/duration
import gleam/time/timestamp
import oas/generator/utils
import overlay/llm/chat
import overlay/llm/tool
import overlay/session as s

pub fn now() {
  let #(sec, ns) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  sec * 1000 + ns / 1_000_000
}

pub fn event(trace_id: String, entry: s.Entry) -> j.Json {
  let #(name, input) = payload(entry.event)
  let ms = entry.time_ms
  let stamp =
    timestamp.from_unix_seconds_and_nanoseconds(
      ms / 1000,
      ms % 1000 * 1_000_000,
    )
  j.object([
    #("id", j.string(trace_id <> "-" <> int.to_string(entry.sequence))),
    #("traceId", j.string(trace_id)),
    #("name", j.string(name)),
    #(
      "startTime",
      j.string(timestamp.to_rfc3339(stamp, duration.milliseconds(0))),
    ),
    #(
      "metadata",
      j.object([
        #("version", j.int(1)),
        #("sequence", j.int(entry.sequence)),
        #("timeMs", j.int(ms)),
      ]),
    ),
    #("input", input),
  ])
}

fn payload(e) {
  case e {
    s.RunStarted(text) -> #("run.started", j.string(text))
    s.Queued(s.Steering, text) -> #("steering.queued", j.string(text))
    s.Queued(s.FollowUp, text) -> #("follow_up.queued", j.string(text))
    s.Delivered(s.Steering, text) -> #("steering.delivered", j.string(text))
    s.Delivered(s.FollowUp, text) -> #("follow_up.delivered", j.string(text))
    s.TurnStarted -> #("turn.started", j.null())
    s.GenerationFinished(c) -> #(
      "generation.finished",
      j.object([
        #("thinking", j.string(c.thinking)),
        #("content", j.string(c.content)),
        #(
          "calls",
          j.array(c.tool_calls, fn(call) {
            j.object([
              #("id", j.string(call.id)),
              #("name", j.string(call.function.name)),
              #("arguments", utils.fields_to_json(call.function.arguments)),
            ])
          }),
        ),
      ]),
    )
    s.ToolStarted(id) -> #("tool.started", j.string(id))
    s.ToolFinished(id, r) -> #(
      "tool.finished",
      j.object([
        #("id", j.string(id)),
        #("text", j.string(r.text)),
        #("images", j.array(r.images, j.string)),
      ]),
    )
    s.ToolInterrupted(id) -> #("tool.interrupted", j.string(id))
    s.TurnEnded -> #("turn.ended", j.null())
    s.Stopping(reason) -> #("run.stopping", outcome(reason))
    s.RunEnded(reason) -> #("run.ended", outcome(reason))
  }
}

fn outcome(reason) {
  case reason {
    s.Finished -> j.string("finished")
    s.Aborted -> j.string("aborted")
    s.Interrupted -> j.string("interrupted")
    s.Failed(reason) -> j.object([#("failed", j.string(reason))])
  }
}

fn call() {
  use id <- d.field("id", d.string)
  use name <- d.field("name", d.string)
  use args <- d.field("arguments", utils.fields_decoder())
  d.success(tool.Call(id, tool.FunctionCall(name, args)))
}

// Only the first row of an atomic update drives replay. Validate all derived
// rows against that same transition, without running the resulting action.
fn command(state) {
  use name <- d.field("name", d.string)
  use ms <- d.field("metadata", d.at(["timeMs"], d.int))
  use message <- d.map(case name, state {
    "run.started", _ -> d.at(["input"], d.string) |> d.map(s.Prompt)
    "steering.queued", _ ->
      d.at(["input"], d.string) |> d.map(s.Enqueue(s.Steering, _))
    "follow_up.queued", _ ->
      d.at(["input"], d.string) |> d.map(s.Enqueue(s.FollowUp, _))
    "generation.finished", s.Running(run) -> {
      use thinking <- d.field("input", d.at(["thinking"], d.string))
      use content <- d.field("input", d.at(["content"], d.string))
      use calls <- d.field("input", d.at(["calls"], d.list(call())))
      d.success(s.Completed(
        run.turn.id,
        Ok(chat.Completion(thinking, content, calls)),
      ))
    }
    "tool.finished", s.Running(s.Run(_, s.Turn(_, s.Executing(key, _, _)))) -> {
      use text <- d.field("input", d.at(["text"], d.string))
      use images <- d.field("input", d.at(["images"], d.list(d.string)))
      d.success(s.Returned(key, tool.Return(text, images)))
    }
    "run.stopping", s.Running(run) -> {
      use input <- d.field("input", utils.any_decoder())
      case input {
        utils.String("aborted") -> d.success(s.Abort)
        utils.String("interrupted") -> d.success(s.Recover)
        _ ->
          d.at(["input", "failed"], d.string)
          |> d.map(fn(reason) { s.Completed(run.turn.id, Error(reason)) })
      }
    }
    _, _ -> d.failure(s.Abort, "session transition")
  })
  #(message, ms)
}

pub fn restore(rows: List(String), time_ms: Int) -> Result(s.Session, Nil) {
  replay(rows, s.new(), 0, time_ms)
}

fn replay(rows, session, sequence, time_ms) {
  case rows {
    [] -> Ok(s.update(session, s.Recover, time_ms).0)
    [row, ..] -> {
      use #(msg, ms) <- result.try(
        j.parse(row, command(s.state(session))) |> result.replace_error(Nil),
      )
      let #(next, _) = s.update(session, msg, ms)
      let expected = s.entries(next, sequence)
      case expected {
        [] -> Error(Nil)
        _ -> {
          use rest <- result.try(validate(rows, expected))
          replay(rest, next, sequence + list.length(expected), time_ms)
        }
      }
    }
  }
}

fn validate(rows, expected) {
  case rows, expected {
    _, [] -> Ok(rows)
    [row, ..rows], [entry, ..entries] -> {
      use trace <- result.try(
        j.parse(row, d.at(["traceId"], d.string)) |> result.replace_error(Nil),
      )
      use actual <- result.try(
        j.parse(row, utils.any_decoder()) |> result.replace_error(Nil),
      )
      let body = event(trace, entry) |> j.to_string
      case j.parse(body, utils.any_decoder()) == Ok(actual) {
        True -> validate(rows, entries)
        False -> Error(Nil)
      }
    }
    [], _ -> Error(Nil)
  }
}
