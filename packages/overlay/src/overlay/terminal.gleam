//// A chat drawn as the lines of a terminal, by the CLI and by the cloud's terminal interface.
//// Each call of the agent's code is shown highlighted and followed by what it returned,
//// or a spinner while it runs. Code in messages is drawn as the code of a call is.
//// Text is wrapped between words, wrapped lines are indented
//// under the prompt of a message and the marker of a list item.

import etui/span
import etui/style
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, Some}
import gleam/result
import gleam/string
import morph/terminal
import morph/terminal/textarea
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm_chat
import overlay/llm/tool

/// What the chat is doing after its messages.
pub type Activity {
  Idle
  /// Waiting for the reply of the llm, with its text streamed so far.
  Thinking(streamed: String)
  /// The calls of the newest message that have no result yet are running or waiting to.
  Working(calls: List(Outcome))
  Failed(reason: String)
}

/// What a call of the agent's code has done.
pub type Outcome {
  Returned(String)
  Running
  Waiting
}

/// Zero-based positions from the start of the conversation and within the
/// assistant message. Provider IDs can repeat or be empty (e.g. Ollama).
pub type LogKey {
  LogKey(message: Int, call: Int)
}

/// Capture these keys by action ref when a batch starts. The positions stay
/// the same when results arrive and the action refs leave the chat.
pub fn log_keys(chat: chat.Chat) -> Dict(Int, LogKey) {
  case chat.status {
    chat.Running(run:, ..) ->
      case run.turn.status {
        agent.Working(calls:, ..) -> {
          let message = list.length(run.prior) + list.length(run.turn.input)
          list.index_fold(calls, dict.new(), fn(keys, call, index) {
            case call.execution {
              agent.Processing(ref) ->
                dict.insert(keys, ref, LogKey(message, index))
              agent.Finished(_) -> keys
            }
          })
        }
        agent.Thinking(..) -> dict.new()
      }
    chat.Ready | chat.Failed(..) -> dict.new()
  }
}

/// Lines of a tool result shown before it is cut short.
const result_lines = 4

/// What an overlay chat is doing, `performing` is the action being performed
/// and `streamed` the text of its reply so far.
pub fn activity(
  chat: chat.Chat,
  performing: Option(Int),
  streamed: String,
) -> Activity {
  case chat.status {
    chat.Ready -> Idle
    chat.Failed(reason:, ..) -> Failed(reason)
    chat.Running(run:, ..) ->
      case run.turn.status {
        agent.Thinking(..) -> Thinking(streamed)
        agent.Working(calls:, ..) ->
          Working(
            list.map(calls, fn(call: agent.RunningToolCall) {
              case call.execution {
                agent.Finished(text) -> Returned(text)
                agent.Processing(ref) if performing == Some(ref) -> Running
                agent.Processing(_) -> Waiting
              }
            }),
          )
      }
  }
}

/// The messages, newest first as a chat keeps them, then what the chat is doing,
/// then messages waiting to steer the agent and to follow up once it would stop.
/// `logs` are what each call wrote, keyed by `log_keys`, newest chunk first.
/// `ticks` turns the spinners, the seconds are shown counting ten ticks a second.
pub fn lines(
  messages: llm_chat.History,
  activity: Activity,
  logs: Dict(LogKey, List(String)),
  steering: List(String),
  follow_ups: List(String),
  ticks: Int,
  width: Int,
) -> List(span.Line) {
  let pending = case activity {
    Working(calls:) -> calls
    _ -> []
  }
  let messages =
    blocks(list.reverse(messages), 0, pending, logs, ticks, width, [])
  let queued = fn(messages) {
    list.flat_map(messages, fn(message) {
      list.append(wrapped("> ", message, width, dimmed()), [blank()])
    })
  }
  let follow_ups = case follow_ups {
    [] -> []
    _ -> [
      span.line_new([span.span_styled("after this reply", dimmed())]),
      ..queued(follow_ups)
    ]
  }
  let status = case activity {
    Thinking("") -> [spinner("thinking", ticks), blank()]
    Thinking(streamed) ->
      list.append(written("", streamed, width, style.default_style()), [
        spinner("thinking", ticks),
        blank(),
      ])
    Failed(reason) ->
      list.append(wrapped("✘ ", reason, width, red()), [blank()])
    Idle | Working(..) -> []
  }
  list.flatten([messages, status, queued(steering), follow_ups])
  |> trim
}

// Without blank lines at the end.
fn trim(lines) {
  let blank = blank()
  list.reverse(lines)
  |> list.drop_while(fn(line) { line == blank })
  |> list.reverse
}

// Messages in order, a call followed by its result.
fn blocks(messages, index, pending, logs, ticks, width, acc) {
  case messages {
    [] -> list.flatten(list.reverse(acc))
    [llm_chat.UserMessage(text:, ..), ..rest] -> {
      let lines =
        list.append(written("> ", text, width, bold()), [
          blank(),
        ])
      blocks(rest, index + 1, pending, logs, ticks, width, [lines, ..acc])
    }
    [llm_chat.AssistantMessage(text:, tool_calls:, ..), ..rest] -> {
      let #(results, rest) = list.split_while(rest, is_result)
      // The newest message has no results while its calls run.
      let outcomes = case results, rest {
        [], [] -> pending
        _, _ ->
          list.map(results, fn(result) { Returned(llm_chat.text(result)) })
      }
      let text = case string.trim(text) {
        "" -> []
        text ->
          list.append(written("", text, width, style.default_style()), [
            blank(),
          ])
      }
      // The agent records results in call order, even for parallel evaluations.
      let initial = #(outcomes, [text, ..acc])
      let #(_, acc) =
        list.index_fold(tool_calls, initial, fn(acc, call, i) {
          let #(outcomes, blocks) = acc
          let #(outcome, rest) = case outcomes {
            [outcome, ..rest] -> #(outcome, rest)
            [] -> #(Waiting, [])
          }
          let written = result.unwrap(dict.get(logs, LogKey(index, i)), [])
          let lines =
            list.flatten([
              call_lines(call, width),
              log_lines(written, width),
              outcome_lines(outcome, ticks, width),
              [blank()],
            ])
          #(rest, [lines, ..blocks])
        })
      let next = index + 1 + list.length(results)
      blocks(rest, next, pending, logs, ticks, width, acc)
    }
    [llm_chat.ToolResultMessage(text:, ..), ..rest] -> {
      let lines =
        list.append(outcome_lines(Returned(text), ticks, width), [blank()])
      blocks(rest, index + 1, pending, logs, ticks, width, [lines, ..acc])
    }
  }
}

fn is_result(message) {
  case message {
    llm_chat.ToolResultMessage(..) -> True
    _ -> False
  }
}

// The code of a call highlighted in a gutter, each line wrapped in it.
fn call_lines(call: tool.Call, width) {
  let tool.FunctionCall(name:, arguments:) = call.function
  case agent.cast_tool_call(name, arguments) {
    Ok(agent.EvaluateStringCode(code)) ->
      code_lines(string.trim(code), terminal.highlight, width)
    Error(_) -> [span.line_new([span.span_styled("│ " <> name, gutter())])]
  }
}

/// Lines written by the code of a call shown before the earlier ones are cut short.
const log_limit = 6

// What the code wrote, the latest lines of it.
fn log_lines(written, width) {
  let lines = case string.split(string.concat(list.reverse(written)), "\n") {
    [] -> []
    lines ->
      case list.reverse(lines) {
        ["", ..lines] -> list.reverse(lines)
        _ -> lines
      }
  }
  let earlier = case list.length(lines) - log_limit {
    hidden if hidden > 0 -> [
      span.line_new([
        span.span_styled("  … " <> count(hidden, "earlier line"), dimmed()),
      ]),
    ]
    _ -> []
  }
  let latest = list.drop(lines, list.length(lines) - log_limit)
  list.append(
    earlier,
    list.flat_map(latest, wrapped("  ", _, width, style.default_style())),
  )
}

fn outcome_lines(outcome, ticks, width) {
  case outcome {
    Returned(text) -> {
      let lines = wrapped("└ ", string.trim(text), width, dimmed())
      case list.length(lines) - result_lines {
        hidden if hidden > 1 ->
          list.append(list.take(lines, result_lines), [
            span.line_new([
              span.span_styled("  … " <> count(hidden, "more line"), dimmed()),
            ]),
          ])
        _ -> lines
      }
    }
    Running -> [spinner("running", ticks)]
    Waiting -> [span.line_new([span.span_styled("└ waiting", dimmed())])]
  }
}

const frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

/// A frame of a spinner for each tick, with the seconds once there has been one.
pub fn spinner(label: String, ticks: Int) -> span.Line {
  let frame = case list.drop(frames, ticks % list.length(frames)) {
    [frame, ..] -> frame
    [] -> ""
  }
  let seconds = case ticks / 10 {
    0 -> ""
    seconds -> " " <> int.to_string(seconds) <> "s"
  }
  span.line_new([
    span.span_styled(frame <> " ", accent()),
    span.span_styled(label <> "…" <> seconds, dimmed()),
  ])
}

/// Text wrapped between words to the width, after a prefix on its first line.
/// Lines that wrap are indented under the prefix, and under the marker of a list item.
pub fn wrapped(
  prefix: String,
  content: String,
  width: Int,
  style: style.Style,
) -> List(span.Line) {
  let indent = string.repeat(" ", string.length(prefix))
  string.split(content, "\n")
  |> list.index_map(fn(line, i) {
    let lead = case i {
      0 -> prefix
      _ -> indent
    }
    prose(lead, indent, line, width, style, fn(text) {
      [span.span_styled(text, style)]
    })
  })
  |> list.flatten
}

/// Text written by a person or the llm, wrapped as `wrapped` wraps it.
/// Code in a fence is drawn in a gutter, highlighted when it is EYG or has no language,
/// and `inline code` is coloured.
pub fn written(
  prefix: String,
  content: String,
  width: Int,
  style: style.Style,
) -> List(span.Line) {
  let indent = string.repeat(" ", string.length(prefix))
  do_written(string.split(content, "\n"), prefix, indent, width, style, [])
}

fn do_written(lines, lead, indent, width, style, acc) {
  case lines {
    [] -> list.flatten(list.reverse(acc))
    [line, ..rest] ->
      case string.trim_start(line) {
        "```" <> language -> {
          // A fence not yet closed, as when the reply is streamed, ends with the text.
          let #(code, rest) =
            list.split_while(rest, fn(line) { !is_fence(line) })
          let rest = list.drop(rest, 1)
          let highlight = case string.trim(language) {
            "" | "eyg" -> terminal.highlight
            _ -> textarea.plain
          }
          let block =
            code_lines(
              string.join(code, "\n"),
              highlight,
              width - string.length(indent),
            )
            |> list.map(fn(line) {
              span.Line(..line, spans: [span.span_plain(lead), ..line.spans])
            })
          do_written(rest, indent, indent, width, style, [block, ..acc])
        }
        _ -> {
          let lines = prose(lead, indent, line, width, style, inline(_, style))
          do_written(rest, indent, indent, width, style, [lines, ..acc])
        }
      }
  }
}

fn is_fence(line) {
  string.starts_with(string.trim_start(line), "```")
}

// Text between backticks is code.
fn inline(text, style) {
  string.split(text, "`")
  |> list.index_map(fn(part, i) {
    case i % 2 {
      0 -> span.span_styled(part, style)
      _ -> span.span_styled(part, accent())
    }
  })
  |> list.filter(fn(span) { span.content != "" })
}

// A line of text after `lead`, its rows wrapped under `indent` and the marker of a list item.
fn prose(lead, indent, line, width, style, styled) {
  let size = marker(line)
  let marker = string.slice(line, 0, size)
  let body = string.drop_start(line, size)
  let rest = indent <> string.repeat(" ", string.length(marker))
  textarea.wrap(styled(body), width - string.length(rest))
  |> list.index_map(fn(row, j) {
    let lead = case j {
      0 -> lead <> marker
      _ -> rest
    }
    span.Line(..row, spans: [
      span.span_styled(lead, style),
      ..trim_end(row.spans)
    ])
  })
}

// Without the spaces a row was broken after.
fn trim_end(spans: List(span.Span)) {
  case list.reverse(spans) {
    [last, ..before] ->
      [span.Span(..last, content: string.trim_end(last.content)), ..before]
      |> list.reverse
      |> list.filter(fn(span) { span.content != "" })
    [] -> []
  }
}

// Code in a gutter, each of its lines wrapped in it.
fn code_lines(code, highlight, width) {
  highlight(code)
  |> list.flat_map(textarea.wrap(_, width - 2))
  |> list.map(fn(line) {
    span.Line(..line, spans: [span.span_styled("│ ", gutter()), ..line.spans])
  })
}

// The length of the spaces at the start of a line, and of the marker of a list item after them.
fn marker(line) {
  let trimmed = string.trim_start(line)
  let leading = string.length(line) - string.length(trimmed)
  case trimmed {
    "- " <> _ | "* " <> _ | "+ " <> _ -> leading + 2
    _ ->
      case string.split_once(trimmed, ". ") {
        Ok(#(number, _)) ->
          case int.parse(number) {
            Ok(_) -> leading + string.length(number) + 2
            Error(_) -> leading
          }
        Error(_) -> leading
      }
  }
}

fn count(n: Int, noun: String) -> String {
  case n {
    1 -> "1 " <> noun
    n -> int.to_string(n) <> " " <> noun <> "s"
  }
}

fn blank() {
  span.line_plain("")
}

fn bold() {
  style.default_style() |> style.add_modifier(style.bold())
}

fn dimmed() {
  style.default_style() |> style.add_modifier(style.dim())
}

fn gutter() {
  style.default_style() |> style.with_fg(style.Indexed(8))
}

fn accent() {
  style.default_style() |> style.with_fg(style.Indexed(6))
}

fn red() {
  style.default_style() |> style.with_fg(style.Indexed(1))
}
