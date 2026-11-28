//// The screen as it is drawn, a frame with a title, the screen's contents, the keys it uses and a status line.

import cloud_client/api
import cloud_client/draft
import cloud_client/editor
import cloud_client/state.{type Model, type Screen}
import etui/buffer
import etui/geometry.{Position}
import etui/span
import etui/style
import etui/text
import etui/widgets/block
import etui/widgets/input
import etui/widgets/list as list_widget
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import morph/terminal
import morph/terminal/field
import morph/terminal/textarea

// The colours of the interface, the code uses the editor's own.
const accent = style.Rgb(97, 175, 239)

const muted = style.Rgb(110, 118, 134)

const green = style.Rgb(152, 195, 121)

const red = style.Rgb(224, 108, 117)

const purple = style.Rgb(198, 120, 221)

const selected = style.Rgb(38, 56, 84)

fn fg(color) {
  style.default_style() |> style.with_fg(color)
}

/// A web page shown beside the screen, a page in the box that is being looked at.
pub fn beside(model: Model) -> option.Option(String) {
  case model.screen {
    state.Files(box:, shown: Some(#(path, _)), ..) ->
      case string.ends_with(path, ".html") {
        True -> Some("/artifacts/" <> box.root <> path)
        False -> None
      }
    _ -> None
  }
}

pub fn render(model: Model) -> buffer.Buffer {
  let #(width, height) = model.size
  let screen = buffer.buffer_new(geometry.rect_new(0, 0, width, height))
  let area = geometry.rect_new(0, 1, width, height - 3)
  let #(title, help) = describe(model.screen)
  let frame =
    block.block_new()
    |> block.with_border(block.Rounded)
    |> block.with_style(muted, style.Default)
    |> block.with_title_styled(
      [
        span.span_styled(
          " " <> title <> " ",
          fg(accent) |> style.add_modifier(style.bold()),
        ),
      ],
      block.Top,
    )
  let inner = block.inner(area, frame)
  let help =
    list.flat_map(help, fn(entry) {
      [
        span.span_styled(" " <> entry.0, fg(accent)),
        span.span_styled(" " <> entry.1 <> " ", fg(muted)),
      ]
    })
  screen
  |> line(0, width, [
    span.span_styled(" EYG", fg(accent) |> style.add_modifier(style.bold())),
    span.span_styled(" cloud", fg(muted)),
    ..case model.me {
      Some(me) -> [
        span.span_styled("  " <> me.organisation, fg(green)),
        span.span_styled("  " <> me.email, fg(muted)),
      ]
      None -> []
    }
  ])
  |> block.render(area, frame)
  |> body(inner, model)
  |> line(height - 2, width, help)
  |> line(height - 1, width, case model.status {
    state.Quiet -> []
    state.Working(text) -> [span.span_styled(" " <> text, fg(muted))]
    state.Problem(text) -> [span.span_styled(" " <> text, fg(red))]
  })
  |> dialog(model)
  // A variable, builtin or file being chosen is in a box over the middle of the screen.
  |> fn(screen) {
    case model.screen {
      state.Terminal(
        draft: draft.Written(structured: True, editor: edited, ..),
        ..,
      ) -> editor.render_input(edited, screen, area)
      _ -> screen
    }
  }
}

// The title of the screen and the keys it uses.
fn describe(screen: Screen) -> #(String, List(#(String, String))) {
  case screen {
    state.SignIn(signing_up: False, ..) -> #("Sign in", [
      #("tab", "next"),
      #("enter", "sign in"),
    ])
    state.SignIn(signing_up: True, ..) -> #("New account", [
      #("tab", "next"),
      #("enter", "make the account"),
    ])
    state.Boxes(..) -> #("Boxes", [
      #("↑↓", "choose"),
      #("enter", "open"),
      #("n", "new box"),
      #("c", "clone"),
      #("t", "terminal"),
      #("r", "recent"),
      #("s", "secrets"),
      #("o", "sign out"),
    ])
    state.Recent(..) -> #("Recent terminals and chats", [
      #("↑↓", "choose"),
      #("enter", "open"),
      #("esc", "back"),
    ])
    state.InBox(box:, ..) -> #(place(box), [
      #("↑↓", "choose"),
      #("enter", "open"),
      #("t", "terminal"),
      #("a", "chat"),
      #("f", "files"),
      #("c", "clone"),
      #("esc", "back"),
    ])
    state.Files(box:, path:, ..) -> #(place(box) <> " " <> path, [
      #("↑↓jk", "move"),
      #("→l enter", "open"),
      #("←h", "up"),
      #("g G", "top bottom"),
      #("a-z", "jump"),
      #("~", "root"),
      #("t", "terminal"),
      #("esc", "back"),
    ])
    state.Terminal(place:, running: True, ..) -> #("Terminal in " <> place, [
      #("ctrl+x", "halt"),
      #("pgup/pgdn", "scroll"),
      #("esc", "back"),
    ])
    state.Terminal(place:, draft: current, ..) -> #(
      "Terminal in " <> place,
      case current {
        draft.Written(structured: True, ..) -> [
          #("enter", "run"),
          #("tab", "text"),
          #("n s v", "number string variable"),
          #("j", "builtin"),
          #("e", "let"),
          #("p", "perform"),
          #("q", "import"),
          #("esc", "back"),
        ]
        _ -> [
          #("enter", "run"),
          #("shift+enter", "new line"),
          #("↑", "earlier"),
          #("tab", "structured"),
          #("ctrl+l", "clear"),
          #("esc", "back"),
        ]
      },
    )
    state.Chat(place:, chat:, ..) -> #(
      "Chat in " <> place <> " with " <> chat.llm,
      case chat.replying {
        True -> [
          #("enter", "add to the reply"),
          #("ctrl+x", "cancel"),
          #("esc", "back"),
        ]
        False -> [
          #("enter", "send"),
          #("shift+enter", "new line"),
          #("pgup/pgdn", "scroll"),
          #("esc", "back"),
        ]
      },
    )
    state.Secrets(..) -> #("Secrets of the organisation", [
      #("↑↓", "choose"),
      #("a", "add"),
      #("d", "delete"),
      #("esc", "back"),
    ])
  }
}

fn place(box: api.Box) {
  case box.name {
    Some(name) -> name
    None -> "unnamed box " <> string.slice(box.id, 0, 8)
  }
}

fn dialog(screen, model: Model) {
  let #(width, height) = model.size
  case model.prompt {
    None -> screen
    Some(state.Prompt(label:, widget:, editing:, ..)) ->
      field.dialog(
        screen,
        geometry.rect_new(0, 0, width, height),
        label,
        widget,
        editing,
      )
  }
}

fn line(screen, y, width, spans) {
  span.render_line(screen, Position(0, y), span.line_new(spans), width)
}

fn body(screen, area: geometry.Rect, model: Model) {
  case model.screen {
    state.SignIn(email:, password:, organisation:, field: at, signing_up:) -> {
      let fields = [
        #("Email", email, False),
        #("Password", password, True),
        ..case signing_up {
          True -> [#("Organisation", organisation, False)]
          False -> []
        }
      ]
      let switch = case signing_up {
        True -> "› Sign in to an account you have"
        False -> "› Make a new account and organisation"
      }
      let switch_row = area.position.y + 1 + list.length(fields) * 2
      let screen =
        buffer.set_string(
          screen,
          Position(area.position.x + 2, switch_row),
          switch,
          case at == list.length(fields) {
            True -> fg(accent) |> style.add_modifier(style.reverse())
            False -> fg(muted)
          },
        )
      list.index_fold(fields, screen, fn(screen, entry, i) {
        let #(label, editing, password) = entry
        let y = area.position.y + 1 + i * 2
        let labelled =
          buffer.set_string(
            screen,
            Position(area.position.x + 2, y),
            label,
            fg(case i == at {
              True -> accent
              False -> muted
            }),
          )
        let widget =
          input.input_new("")
          |> input.with_password(password)
        let row =
          geometry.rect_new(
            area.position.x + 16,
            y,
            int.max(1, area.size.width - 18),
            1,
          )
        case i == at {
          True -> field.render(labelled, row, widget, editing)
          False -> input.render(labelled, row, widget, editing)
        }
      })
    }
    state.Boxes(boxes: [], ..) ->
      hint(
        screen,
        area,
        "No boxes yet, press n to make one or t to start a terminal",
      )
    state.Boxes(boxes:, selected: chosen) ->
      list.map(boxes, fn(box) {
        place(box) <> "  " <> string.slice(box.id, 0, 8)
      })
      |> menu(screen, area, chosen)
    state.Recent(items: [], ..) -> hint(screen, area, "Nothing yet")
    state.Recent(items:, selected: chosen) ->
      list.map(items, describe_listed)
      |> menu(screen, area, chosen)
    state.InBox(items: [], ..) ->
      hint(
        screen,
        area,
        "No terminals or chats yet, press t for a terminal, a for a chat or f for the files",
      )
    state.InBox(items:, selected: chosen, ..) ->
      list.map(items, describe_listed)
      |> menu(screen, area, chosen)
    state.Files(entries:, selected: chosen, shown:, ..) -> {
      let listing = case entries {
        [] -> ["(empty)"]
        _ ->
          list.map(entries, fn(entry: api.Entry) {
            case entry.directory {
              True -> entry.name <> "/"
              False -> entry.name <> "  " <> size(entry.size)
            }
          })
      }
      case shown {
        None -> menu(listing, screen, area, chosen)
        Some(#(path, contents)) -> {
          let left = int.min(40, area.size.width / 3)
          let screen =
            menu(
              listing,
              screen,
              geometry.rect_new(
                area.position.x,
                area.position.y,
                left,
                area.size.height,
              ),
              chosen,
            )
          let right =
            geometry.rect_new(
              area.position.x + left + 1,
              area.position.y,
              area.size.width - left - 1,
              area.size.height,
            )
          let lines =
            [span.line_new([span.span_styled(path, fg(accent))])]
            |> list.append(
              string.split(contents, "\n")
              |> list.flat_map(text.wrap(_, right.size.width))
              |> list.map(fn(line) {
                span.line_new([span.span_styled(line, style.default_style())])
              }),
            )
          draw(screen, right, list.take(lines, right.size.height))
        }
      }
    }
    state.Terminal(turns:, draft: current, running:, scroll: back, ..) -> {
      let columns = area.size.width
      let log = list.flat_map(turns, fn(turn) { turn_lines(turn, columns) })
      let #(drafted, _) = draft.lines(current, !running, columns - 2)
      let drafted = prompted(drafted)
      log_and_draft(screen, area, log, drafted, back)
    }
    state.Chat(chat:, draft: current, arriving:, scroll: back, ..) -> {
      let columns = area.size.width
      let log =
        list.flat_map(chat.messages, fn(message) {
          message_lines(message, columns)
        })
      let log = case chat.replying, arriving {
        True, #(thinking, text) ->
          list.flatten([
            log,
            case thinking {
              "" -> []
              _ ->
                wrapped(
                  "thinking ",
                  thinking,
                  columns,
                  fg(muted) |> style.add_modifier(style.dim()),
                )
            },
            case text {
              "" -> [span.line_new([span.span_styled("…", fg(muted))])]
              _ -> wrapped("llm ", text, columns, fg(purple))
            },
          ])
        False, _ -> log
      }
      let #(drafted, _) = draft.lines(current, True, columns - 2)
      log_and_draft(screen, area, log, prompted(drafted), back)
    }
    state.Secrets(names: [], ..) ->
      hint(
        screen,
        area,
        "No secrets, press a to add one, code in every box can read them",
      )
    state.Secrets(names:, selected: chosen) ->
      list.map(names, fn(name) { name <> "  ••••••" })
      |> menu(screen, area, chosen)
  }
}

fn describe_listed(listed: api.Listed) {
  let box = case listed.box_name {
    Some(name) -> name
    None -> "unnamed box"
  }
  case listed.kind {
    api.TerminalBy(by) ->
      "terminal "
      <> string.slice(listed.id, 0, 8)
      <> "  in "
      <> box
      <> "  by "
      <> by
    api.ChatWith(llm) ->
      "chat "
      <> string.slice(listed.id, 0, 8)
      <> "  in "
      <> box
      <> "  with "
      <> llm
  }
}

fn size(bytes) {
  case bytes < 1024 {
    True -> int.to_string(bytes) <> " B"
    False -> int.to_string(bytes / 1024) <> " KB"
  }
}

fn hint(screen, area: geometry.Rect, text) {
  buffer.set_string(screen, area.position, text, fg(muted))
}

// The log fills the area above the draft, scrolled `back` lines from its end.
fn log_and_draft(screen, area: geometry.Rect, log, drafted, back) {
  let drafted = list.take(drafted, int.max(1, area.size.height / 2))
  let room = area.size.height - list.length(drafted) - 1
  let total = list.length(log)
  let back = int.min(back, int.max(0, total - room))
  let shown =
    log
    |> list.drop(int.max(0, total - room - back))
    |> list.take(room)
  let screen =
    draw(
      screen,
      geometry.rect_new(area.position.x, area.position.y, area.size.width, room),
      shown,
    )
  draw(
    screen,
    geometry.rect_new(
      area.position.x,
      area.position.y + room + 1,
      area.size.width,
      list.length(drafted),
    ),
    drafted,
  )
}

fn draw(screen, area: geometry.Rect, lines: List(span.Line)) {
  list.index_fold(lines, screen, fn(screen, line, i) {
    span.render_line(
      screen,
      Position(area.position.x, area.position.y + i),
      line,
      area.size.width,
    )
  })
}

fn turn_lines(turn: api.Turn, columns) {
  let code = case turn.input {
    draft.Code(code) ->
      textarea.lines(
        textarea.from_string(code),
        terminal.highlight,
        columns - 2,
        False,
      ).0
    draft.Program(program) -> editor.program_lines(program)
  }
  let code = prompted(code)
  case turn.ended {
    None ->
      list.append(code, [
        span.line_new([span.span_styled("running…", fg(muted))]),
      ])
    Some(api.Ended(output:, outcome:)) ->
      list.flatten([
        code,
        list.flat_map(output, fn(line) { wrapped("", line, columns, fg(muted)) }),
        case outcome {
          Ok("") -> []
          Ok(value) -> wrapped("= ", value, columns, fg(green))
          Error(reason) -> wrapped("! ", reason, columns, fg(red))
        },
      ])
  }
}

fn message_lines(message: api.Message, columns) {
  case message {
    api.User(text) ->
      wrapped(
        "you ",
        text,
        columns,
        fg(accent) |> style.add_modifier(style.bold()),
      )
    api.Assistant(text:, calls:) ->
      list.append(
        case text {
          "" -> []
          _ -> wrapped("llm ", text, columns, fg(purple))
        },
        list.map(calls, fn(call) {
          span.line_new([span.span_styled("→ " <> call, fg(muted))])
        }),
      )
    api.Tool(text) -> {
      let first = case string.split(text, "\n") {
        [first, ..] -> first
        [] -> ""
      }
      [
        span.line_new([
          span.span_styled(
            "← " <> string.slice(first, 0, columns - 2),
            fg(muted),
          ),
        ]),
      ]
    }
  }
}

fn wrapped(prefix, content, columns, style) {
  string.split(prefix <> content, "\n")
  |> list.flat_map(text.wrap(_, columns))
  |> list.map(fn(line) { span.line_new([span.span_styled(line, style)]) })
}

fn prompted(lines: List(span.Line)) {
  list.index_map(lines, fn(line, i) {
    let prompt = case i {
      0 -> "> "
      _ -> "  "
    }
    span.Line(..line, spans: [
      span.span_styled(prompt, fg(accent)),
      ..line.spans
    ])
  })
}

fn menu(items, screen, area, chosen) {
  list_widget.list_new(items)
  |> list_widget.with_highlight_style(
    fg(style.Rgb(255, 255, 255))
    |> style.with_bg(selected)
    |> style.add_modifier(style.bold()),
  )
  |> list_widget.render_stateful(
    screen,
    area,
    _,
    list_widget.ListState(chosen, 0),
  )
}
