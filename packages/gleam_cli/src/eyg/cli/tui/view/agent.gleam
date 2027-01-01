//// The conversation with the agent above the message being drafted, drawn as overlay draws a chat.

import etui/buffer
import etui/geometry
import etui/span
import etui/style
import etui/widgets/paragraph
import eyg/cli/internal/roles
import eyg/cli/tui/agent
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import javascript/mutable_reference as reference
import morph/terminal/textarea
import overlay/chat
import overlay/terminal
import touch_grass/role

type Layout {
  Layout(
    content: geometry.Rect,
    footer: geometry.Rect,
    log: List(span.Line),
    drafted: List(span.Line),
    room: Int,
    max_scroll: Int,
  )
}

fn layout(
  area: geometry.Rect,
  agent: Result(agent.Agent, String),
  cache: Cache,
) -> Layout {
  let assert [content, footer] =
    geometry.split_v(area, [geometry.Fill, geometry.Length(2)])
  let width = content.size.width
  let #(log, drafted) = case agent {
    Ok(agent) -> {
      let #(drafted, cursor) =
        textarea.lines(agent.draft, textarea.plain, width - 2, True)
      let height = int.max(1, content.size.height / 2)
      let drafted =
        drafted
        |> list.drop(int.max(0, cursor + 1 - height))
        |> list.take(height)
      #(cached(cache, agent, width), prompted(drafted))
    }
    Error(reason) -> #(unconfigured(reason, width), [])
  }
  let room = int.max(0, content.size.height - list.length(drafted) - 1)
  let max_scroll = int.max(0, list.length(log) - room)
  Layout(content, footer, log, drafted, room, max_scroll)
}

pub fn scroll_limit(
  area: geometry.Rect,
  cache: Cache,
  agent: agent.Agent,
) -> Int {
  layout(area, Ok(agent), cache).max_scroll
}

pub fn render(
  buf: buffer.Buffer,
  area: geometry.Rect,
  agent: Result(agent.Agent, String),
  cache: Cache,
) -> buffer.Buffer {
  let Layout(content, footer, log, drafted, room, max_scroll) =
    layout(area, agent, cache)
  let width = content.size.width
  let #(scroll, hints) = case agent {
    Ok(agent) -> #(int.min(agent.scroll, max_scroll), hints(agent.chat))
    Error(_) -> #(0, "/ commands")
  }
  let shown =
    log
    |> list.drop(max_scroll - scroll)
    |> list.take(room)
  // Like a shell, the end of the conversation is kept just above the draft.
  let log_area =
    geometry.rect_new(
      content.position.x,
      content.position.y + room - list.length(shown),
      width,
      list.length(shown),
    )
  let draft_area =
    geometry.rect_new(
      content.position.x,
      geometry.bottom(content) - list.length(drafted),
      width,
      list.length(drafted),
    )
  let hints = case scroll {
    0 -> hints
    _ -> "end jump to bottom · " <> hints
  }
  buf
  |> paragraph.render_styled(log_area, shown)
  |> paragraph.render_styled(draft_area, drafted)
  |> paragraph.render_styled(footer, [
    identity(agent),
    dim(hints <> " · ctrl+q quit"),
  ])
}

// The keys that do something now.
fn hints(chat: chat.Chat) {
  case chat.status {
    chat.Ready -> "/ commands · enter send · pgup scroll"
    chat.Running(..) -> "enter steer · tab follow up · esc stop"
    chat.Failed(..) -> "ctrl+r retry · esc discard"
  }
}

fn unconfigured(reason, width) {
  list.flatten([
    [bold("EYG agent"), blank()],
    terminal.wrapped("✘ ", reason, width, red()),
    [blank()],
    terminal.wrapped(
      "",
      "Press / for commands, /shell writes and runs EYG.",
      width,
      dimmed(),
    ),
  ])
}

pub opaque type Cache {
  Cache(
    reference.MutableReference(
      option.Option(#(Int, agent.Agent, List(span.Line))),
    ),
  )
}

pub fn cache() {
  Cache(reference.new(None))
}

fn cached(cache: Cache, agent: agent.Agent, width) {
  let Cache(ref) = cache
  case reference.get(ref) {
    Some(#(w, old, lines))
      if w == width
      && old.chat == agent.chat
      && old.logs == agent.logs
      && old.notice == agent.notice
      && old.performing == agent.performing
      && old.ticks == agent.ticks
      && old.streamed == agent.streamed
    -> lines
    _ -> {
      let lines = conversation(agent, width)
      let _ = reference.set(ref, Some(#(width, agent, lines)))
      lines
    }
  }
}

fn conversation(agent: agent.Agent, width) {
  let chat = agent.chat
  let messages = chat.messages(chat)
  let welcome = case messages {
    [] -> [
      bold("EYG agent"),
      case agent.runtime_context.role {
        None ->
          span.line_new([
            span.span_styled(
              "The agent has your full access. Use /role to limit it.",
              yellow(),
            ),
          ])
        Some(_) -> dim("Use /role to switch the agent's role.")
      },
      dim("Press / for commands."),
    ]
    _ -> []
  }
  let streamed = case agent.streamed {
    Some(stream) if agent.compacting == None -> stream.completion.content
    _ -> ""
  }
  let activity = terminal.activity(chat, agent.performing, streamed)
  let lines =
    terminal.lines(
      messages,
      activity,
      agent.logs,
      chat.steering(chat),
      chat.follow_ups(chat),
      agent.ticks,
      width,
    )
  let notice = case agent.notice {
    Some(notice) -> [blank(), ..terminal.wrapped("■ ", notice, width, yellow())]
    None -> []
  }
  list.flatten([welcome, lines, notice])
}

fn prompted(lines: List(span.Line)) {
  list.index_map(lines, fn(line, i) {
    let prompt = case i {
      0 -> span.span_styled("> ", accent())
      _ -> span.span_plain("  ")
    }
    span.Line(..line, spans: [prompt, ..line.spans])
  })
}

fn bold(text) {
  span.line_new([
    span.span_styled(
      text,
      style.default_style() |> style.add_modifier(style.bold()),
    ),
  ])
}

fn dim(text) {
  span.line_new([span.span_styled(text, dimmed())])
}

fn blank() {
  span.line_plain("")
}

fn dimmed() {
  style.default_style() |> style.add_modifier(style.dim())
}

fn accent() {
  style.default_style() |> style.with_fg(style.Indexed(6))
}

fn red() {
  style.default_style() |> style.with_fg(style.Indexed(1))
}

fn yellow() {
  style.default_style() |> style.with_fg(style.Indexed(3))
}

// The latest reply's context against the limit where compaction starts.
fn context(current: agent.Agent) -> String {
  let count = case current.compacting {
    Some(_) -> "compacting…"
    None ->
      approximate(current.context_tokens)
      <> "/"
      <> approximate(agent.context_limit(current))
      <> " context"
  }
  case current.omitted {
    0 -> count
    n -> count <> " · " <> int.to_string(n) <> " summarized"
  }
}

// A token count as 5.3M, 182k or 940.
fn approximate(n: Int) -> String {
  case n {
    _ if n >= 1_000_000 -> million(n)
    _ if n >= 1000 -> int.to_string(n / 1000) <> "k"
    _ -> int.to_string(n)
  }
}

fn million(n: Int) -> String {
  let digits = int.to_string(n / 100_000)
  string.slice(digits, 0, string.length(digits) - 1)
  <> "."
  <> string.slice(digits, string.length(digits) - 1, 1)
  <> "M"
}

fn identity(agent: Result(agent.Agent, String)) {
  case agent {
    Ok(current) -> {
      let role = current.runtime_context.role
      let colour = case role {
        None -> yellow()
        Some(role) -> {
          let index = case role.colour {
            role.Red -> 1
            role.Green -> 2
            role.Yellow -> 3
            role.Blue -> 4
            role.Magenta -> 5
            role.Cyan -> 6
          }
          style.default_style() |> style.with_fg(style.Indexed(index))
        }
      }
      span.line_new([
        span.span_styled(roles.name(role), colour),
        span.span_styled(
          " · "
            <> current.provider_name
            <> " / "
            <> current.chat.llm.model
            <> " · "
            <> context(current),
          dimmed(),
        ),
      ])
    }
    Error(_) -> dim("No provider")
  }
}
