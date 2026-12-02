//// The screen, an etui buffer drawn as text with a span for each run of cells in the same style.
//// Key presses are given with the names etui uses for them, with `ctrl+`, `alt+` or `shift+` before them.
//// A page can be shown beside the screen, in a frame that cannot reach the terminal or anything else on its site.
//// On a wide screen it is on the right, on a narrow screen it fills most of the screen and the terminal is a strip above it.

import etui/buffer
import etui/geometry
import etui/style
import gleam/dynamic/decode
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import lustre/event

const foreground = "#ddd"

const background = "#181818"

const layout =
  "
.screen { display: flex; height: 100vh; height: 100dvh; }
.screen pre { flex: 1 1 0; min-width: 0; min-height: 0; box-sizing: border-box; overflow: hidden; }
.screen iframe { flex: 1 1 0; min-width: 0; min-height: 0; border: 0; background: #fff; }
@media (max-width: 800px) {
  .screen.beside { flex-direction: column; }
  .screen.beside pre { flex: 0 0 auto; height: calc(12 * 1.15 * 14px + 2rem); }
}
"

/// The screen, and the page at the `beside` url if there is one.
pub fn view(
  screen: buffer.Buffer,
  beside: Option(String),
  on_key: fn(String) -> msg,
  on_scroll: fn(Int) -> msg,
  on_click: fn(Float, Float) -> msg,
) -> Element(msg) {
  html.div(
    [
      attribute.class(case beside {
        Some(_) -> "screen beside"
        None -> "screen"
      }),
    ],
    [
      html.style([], layout),
      text(screen, on_key, on_scroll, on_click),
      ..case beside {
        // Scripts in the page run, but it has its own origin so it cannot read anything of the terminal's site.
        Some(url) -> [
          html.iframe([
            attribute.src(url),
            attribute.attribute("sandbox", "allow-scripts"),
            attribute.attribute("referrerpolicy", "no-referrer"),
            attribute.title("Artifact"),
          ]),
        ]
        None -> []
      }
    ],
  )
}

fn text(screen, on_key, on_scroll, on_click) {
  html.pre(
    [
      attribute.class("terminal"),
      attribute.tabindex(0),
      attribute.autofocus(True),
      attribute.attribute("aria-label", "EYG cloud"),
      attribute.style("font", "14px/1.15 monospace"),
      attribute.style("font-variant-ligatures", "none"),
      attribute.style("white-space", "pre"),
      attribute.style("margin", "0"),
      attribute.style("outline", "none"),
      attribute.style("padding", "1rem"),
      attribute.style("color", foreground),
      attribute.style("background", background),
      event.on("keydown", key(on_key)),
      // The wheel scrolls three lines a step, up is back.
      event.on("wheel", {
        use delta <- decode.field(
          "deltaY",
          decode.one_of(decode.float, [decode.int |> decode.map(int.to_float)]),
        )
        case delta <. 0.0, delta >. 0.0 {
          True, _ -> decode.success(on_scroll(3))
          _, True -> decode.success(on_scroll(-3))
          _, _ -> decode.failure(on_scroll(0), "Scroll")
        }
      })
        |> event.prevent_default,
      event.on("click", {
        use x <- decode.field(
          "clientX",
          decode.one_of(decode.float, [decode.int |> decode.map(int.to_float)]),
        )
        use y <- decode.field(
          "clientY",
          decode.one_of(decode.float, [decode.int |> decode.map(int.to_float)]),
        )
        decode.success(on_click(x, y))
      }),
    ],
    spans(screen, foreground, background),
  )
}

/// The cells of a screen as text, a span for each run of cells in the same style.
/// Cells without a colour are drawn in `foreground` on `background`.
pub fn spans(
  screen: buffer.Buffer,
  foreground: String,
  background: String,
) -> List(Element(msg)) {
  list.repeat(Nil, buffer.height(screen))
  |> list.index_map(fn(_, y) {
    list.repeat(Nil, buffer.width(screen))
    |> list.index_map(fn(_, x) {
      buffer.get_cell(screen, geometry.Position(x, y))
    })
    |> runs([])
    |> list.map(run(_, foreground, background))
    |> list.append([html.text("\n")])
  })
  |> list.flatten
}

/// Decode a key press with the names etui uses, with `ctrl+`, `alt+` or `shift+` before them.
/// Keys that only modify others, such as Shift, are not sent on their own.
/// Shift is only named for keys that are not characters, a shifted character is already different.
pub fn key(on_key: fn(String) -> msg) -> decode.Decoder(msg) {
  use key <- decode.field("key", decode.string)
  use ctrl <- decode.field("ctrlKey", decode.bool)
  use meta <- decode.field("metaKey", decode.bool)
  use alt <- decode.field("altKey", decode.bool)
  use shift <- decode.field("shiftKey", decode.bool)
  let named = [
    #("ArrowUp", "up"),
    #("ArrowDown", "down"),
    #("ArrowLeft", "left"),
    #("ArrowRight", "right"),
    #("Escape", "esc"),
    #("Enter", "enter"),
    #("Backspace", "backspace"),
    #("Delete", "delete"),
    #("Home", "home"),
    #("End", "end"),
    #("Tab", "tab"),
    #("PageUp", "pageup"),
    #("PageDown", "pagedown"),
  ]
  let modifiers = fn(name, shifted) {
    let name = case shifted {
      True -> "shift+" <> name
      False -> name
    }
    let name = case alt {
      True -> "alt+" <> name
      False -> name
    }
    case ctrl || meta {
      True -> "ctrl+" <> name
      False -> name
    }
  }
  case list.key_find(named, key), string.length(key) {
    Ok(name), _ -> decode.success(on_key(modifiers(name, shift)))
    Error(Nil), 1 -> decode.success(on_key(modifiers(key, False)))
    Error(Nil), _ -> decode.failure(on_key(key), "Key")
  }
}

// Cells in the same style, newest first. The second cell of a wide character has no content.
// Line drawing characters are painted, so they only share a run with the same horizontal line.
fn runs(cells: List(buffer.Cell), acc) {
  case cells, acc {
    [], _ ->
      list.reverse(
        list.map(acc, fn(run: #(style.Style, String, String, Int)) {
          #(run.0, run.1, run.3)
        }),
      )
    [buffer.Cell(content: buffer.Continuation, ..), ..cells],
      [#(style, text, last, n), ..acc]
    -> runs(cells, [#(style, text, last, n + 1), ..acc])
    [buffer.Cell(content: buffer.Continuation, ..), ..cells], _ ->
      runs(cells, acc)
    [buffer.Cell(content: buffer.Content(symbol, _), style:, ..), ..cells],
      [#(previous, text, last, n), ..acc]
      if previous == style
    ->
      case joins(last, symbol) {
        True -> runs(cells, [#(style, text <> symbol, symbol, n + 1), ..acc])
        False ->
          runs(cells, [
            #(style, symbol, symbol, 1),
            #(previous, text, last, n),
            ..acc
          ])
      }
    [buffer.Cell(content: buffer.Content(symbol, _), style:, ..), ..cells], _ ->
      runs(cells, [#(style, symbol, symbol, 1), ..acc])
  }
}

fn joins(last: String, symbol: String) -> Bool {
  case arms(last), arms(symbol) {
    Error(Nil), Error(Nil) -> True
    Ok(#(False, False, True, True, _)), Ok(_) -> last == symbol
    _, _ -> False
  }
}

/// The arms of a line drawing character, up, down, left and right, and its weight.
/// Weight 1 is light, 2 heavy and 3 double.
fn arms(symbol: String) -> Result(#(Bool, Bool, Bool, Bool, Int), Nil) {
  case symbol {
    "─" -> Ok(#(False, False, True, True, 1))
    "│" -> Ok(#(True, True, False, False, 1))
    "╭" | "┌" -> Ok(#(False, True, False, True, 1))
    "╮" | "┐" -> Ok(#(False, True, True, False, 1))
    "╰" | "└" -> Ok(#(True, False, False, True, 1))
    "╯" | "┘" -> Ok(#(True, False, True, False, 1))
    "├" -> Ok(#(True, True, False, True, 1))
    "┤" -> Ok(#(True, True, True, False, 1))
    "┬" -> Ok(#(False, True, True, True, 1))
    "┴" -> Ok(#(True, False, True, True, 1))
    "┼" -> Ok(#(True, True, True, True, 1))
    "━" -> Ok(#(False, False, True, True, 2))
    "┠" -> Ok(#(True, True, False, True, 4))
    "┨" -> Ok(#(True, True, True, False, 4))
    "╟" -> Ok(#(True, True, False, True, 5))
    "╢" -> Ok(#(True, True, True, False, 5))
    "┃" -> Ok(#(True, True, False, False, 2))
    "┏" -> Ok(#(False, True, False, True, 2))
    "┓" -> Ok(#(False, True, True, False, 2))
    "┗" -> Ok(#(True, False, False, True, 2))
    "┛" -> Ok(#(True, False, True, False, 2))
    "═" -> Ok(#(False, False, True, True, 3))
    "║" -> Ok(#(True, True, False, False, 3))
    "╔" -> Ok(#(False, True, False, True, 3))
    "╗" -> Ok(#(False, True, True, False, 3))
    "╚" -> Ok(#(True, False, False, True, 3))
    "╝" -> Ok(#(True, False, True, False, 3))
    _ -> Error(Nil)
  }
}

/// CSS backgrounds that draw a line drawing character, lines snap to whole pixels.
fn paint(arms, fg: String, bg: String) -> String {
  let #(up, down, left, right, weight) = arms
  // Weights 4 and 5 are heavy and double sides with a light line across.
  let #(vertical, horizontal) = case weight {
    4 -> #(2, 1)
    5 -> #(3, 1)
    w -> #(w, w)
  }
  let stripes = fn(weight) {
    case weight {
      1 -> [#("0px", "1px")]
      2 -> [#("-1px", "1px")]
      _ -> [#("-2px", "-1px"), #("1px", "2px")]
    }
  }
  // Where the outermost stripes of a weight start and end, from the middle of the cell.
  let edges = fn(weight) {
    case weight {
      1 -> #("0px", "1px")
      2 -> #("-1px", "1px")
      _ -> #("-2px", "2px")
    }
  }
  let negate = fn(offset) {
    case string.starts_with(offset, "-") {
      True -> string.drop_start(offset, 1)
      False -> "-" <> offset
    }
  }
  let stripe = fn(direction, from, to) {
    "linear-gradient("
    <> direction
    <> ", transparent calc(50% + "
    <> from
    <> "), "
    <> fg
    <> " calc(50% + "
    <> from
    <> "), "
    <> fg
    <> " calc(50% + "
    <> to
    <> "), transparent calc(50% + "
    <> to
    <> "))"
  }
  let arm = fn(on, weight, direction, place) {
    case on {
      False -> []
      True ->
        list.map(stripes(weight), fn(s) {
          stripe(direction, s.0, s.1) <> " " <> place <> " no-repeat"
        })
    }
  }
  // Arms stop at the far side of the line they meet, so corners are square.
  let #(top, bottom) = edges(horizontal)
  let #(near, far) = edges(vertical)
  [
    arm(up, vertical, "to right", "top / 100% calc(50% + " <> bottom <> ")"),
    arm(
      down,
      vertical,
      "to right",
      "bottom / 100% calc(50% + " <> negate(top) <> ")",
    ),
    arm(left, horizontal, "to bottom", "left / calc(50% + " <> far <> ") 100%"),
    arm(
      right,
      horizontal,
      "to bottom",
      "right / calc(50% + " <> negate(near) <> ") 100%",
    ),
  ]
  |> list.flatten
  |> list.append([bg])
  |> string.join(", ")
}

fn run(run: #(style.Style, String, Int), foreground, background) {
  let #(s, text, cells) = run
  let fg = color(s.fg, foreground, background)
  let bg = color(s.bg, background, background)
  let #(fg, bg) = case style.has(s.modifier, style.reverse()) {
    True -> #(bg, fg)
    False -> #(fg, bg)
  }
  // Block characters are painted, like a terminal does, so they fill the cell whatever the font.
  let #(background, text) = case
    only(text, "▀"),
    only(text, "▄"),
    only(text, "█")
  {
    True, _, _ -> #(
      "linear-gradient(" <> fg <> " 50%, " <> bg <> " 50%)",
      blank(text),
    )
    _, True, _ -> #(
      "linear-gradient(" <> bg <> " 50%, " <> fg <> " 50%)",
      blank(text),
    )
    _, _, True -> #(fg, blank(text))
    _, _, _ ->
      case only(text, "▌"), only(text, "▐") {
        True, _ -> #(
          "linear-gradient(to right, " <> fg <> " 50%, " <> bg <> " 50%)",
          blank(text),
        )
        _, True -> #(
          "linear-gradient(to right, " <> bg <> " 50%, " <> fg <> " 50%)",
          blank(text),
        )
        _, _ ->
          case string.first(text) {
            Ok(first) ->
              case arms(first), only(text, first) {
                Ok(arms), True -> #(paint(arms, fg, bg), blank(text))
                _, _ -> #(bg, text)
              }
            Error(Nil) -> #(bg, text)
          }
      }
  }
  let flags =
    [
      #(style.bold(), "font-weight", "bold"),
      #(style.dim(), "opacity", "0.65"),
      #(style.underline(), "text-decoration-line", "underline"),
    ]
    |> list.filter(fn(flag) { style.has(s.modifier, flag.0) })
    |> list.map(fn(flag) { attribute.style(flag.1, flag.2) })
  // Spans are as wide as their cells, not their glyphs, so columns line up on every row.
  html.span(
    [
      attribute.style("color", fg),
      attribute.style("background", background),
      attribute.style(
        "width",
        "calc(" <> int.to_string(cells) <> " * var(--cell-w))",
      ),
      ..flags
    ],
    [html.text(text)],
  )
}

fn only(text: String, block: String) -> Bool {
  text != "" && string.replace(text, block, "") == ""
}

fn blank(text: String) -> String {
  string.repeat(" ", string.length(text))
}

fn color(color: style.Color, default: String, background: String) -> String {
  case color {
    style.Default -> default
    style.Rgb(r, g, b) ->
      "rgb(" <> string.join(list.map([r, g, b], int.to_string), ",") <> ")"
    style.Indexed(index) ->
      [
        background, "#e06c75", "#98c379", "#e5c07b", "#61afef", "#c678dd",
        "#56b6c2", foreground, "#666", "#e06c75", "#98c379", "#e5c07b",
        "#61afef", "#c678dd", "#56b6c2", "#fff",
      ]
      |> list.drop(index)
      |> list.first
      |> result.unwrap(default)
  }
}
