//// Drawing an interface into an etui buffer: text, boxes, buttons, fields and pictures.
//// A frame keeps the buffer and the places that do something when clicked.

import etui/buffer
import etui/geometry
import etui/style
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import showcase/canvas.{type Rgb, type Shape, type View}
import showcase/design.{type Border, type Design}
import showcase/model.{type Action}

pub const width = 240

pub const height = 64

pub type Frame {
  Frame(
    buffer: buffer.Buffer,
    hot: List(#(geometry.Rect, Action)),
    design: Design,
  )
}

pub fn new(design: Design) -> Frame {
  let screen = buffer.buffer_new(geometry.rect_new(0, 0, width, height))
  Frame(screen, [], design)
  |> fill(0, 0, width, height, design.page)
}

/// Do `action` when any cell of the rectangle is clicked, the latest added is on top.
pub fn hot(frame: Frame, x, y, w, h, action: Action) -> Frame {
  Frame(..frame, hot: [#(geometry.rect_new(x, y, w, h), action), ..frame.hot])
}

/// The action of a click at a cell.
pub fn hit(frame: Frame, x: Int, y: Int) -> Option(Action) {
  list.find(frame.hot, fn(entry) {
    geometry.contains(entry.0, geometry.Position(x, y))
  })
  |> option.from_result
  |> option.map(fn(entry) { entry.1 })
}

fn cell(symbol: String, fg: Rgb, bg: Rgb, modifier: style.Modifier) {
  buffer.Cell(
    buffer.Content(symbol, 1),
    style.new(canvas.color(fg), canvas.color(bg), modifier),
    "",
  )
}

fn under(existing: buffer.Cell, page: Rgb) -> Rgb {
  let #(top, bottom) = canvas.halves(existing, page)
  canvas.mix(top, bottom, 0.5)
}

pub fn fill(frame: Frame, x, y, w, h, color: Rgb) -> Frame {
  let c = cell(" ", color, color, style.none())
  let screen =
    canvas.each(frame.buffer, geometry.rect_new(x, y, w, h), fn(_, _, _) {
      Ok(c)
    })
  Frame(..frame, buffer: screen)
}

/// Darken or lighten every cell of a rectangle toward `color`, as a scrim behind a dialog.
pub fn scrim(frame: Frame, x, y, w, h, color: Rgb, amount: Float) -> Frame {
  let page = frame.design.page
  let screen =
    canvas.each(frame.buffer, geometry.rect_new(x, y, w, h), fn(_, _, c) {
      let bg = canvas.from_color(c.style.bg, page)
      let fg = canvas.from_color(c.style.fg, frame.design.ink)
      Ok(
        buffer.Cell(
          ..c,
          style: style.Style(
            ..c.style,
            fg: canvas.color(canvas.mix(fg, color, amount)),
            bg: canvas.color(canvas.mix(bg, color, amount)),
          ),
        ),
      )
    })
  Frame(..frame, buffer: screen)
}

pub type Ink {
  Ink(fg: Rgb, bg: Option(Rgb), bold: Bool, underline: Bool)
}

pub fn ink(fg: Rgb) -> Ink {
  Ink(fg, None, False, False)
}

pub fn bold(ink: Ink) -> Ink {
  Ink(..ink, bold: True)
}

pub fn on(ink: Ink, bg: Rgb) -> Ink {
  Ink(..ink, bg: Some(bg))
}

pub fn underlined(ink: Ink) -> Ink {
  Ink(..ink, underline: True)
}

/// Write text along a row, clipped to the screen. Without a background it keeps the colour under it.
pub fn text(frame: Frame, x: Int, y: Int, s: String, ink: Ink) -> Frame {
  // A line break inside a row would break the row on the page.
  let chars =
    string.to_graphemes(s)
    |> list.map(fn(c) {
      case c {
        "\n" | "\r" | "\r\n" | "\t" -> " "
        _ -> c
      }
    })
  let modifier =
    style.none()
    |> fn(m) {
      case ink.bold {
        True -> style.add(m, style.bold())
        False -> m
      }
    }
    |> fn(m) {
      case ink.underline {
        True -> style.add(m, style.underline())
        False -> m
      }
    }
  let page = frame.design.page
  let screen =
    canvas.each(
      frame.buffer,
      geometry.rect_new(x, y, list.length(chars), 1),
      fn(i, _, existing) {
        case list.drop(chars, i) {
          [char, ..] ->
            Ok(cell(
              char,
              ink.fg,
              option.unwrap(ink.bg, under(existing, page)),
              modifier,
            ))
          [] -> Error(Nil)
        }
      },
    )
  Frame(..frame, buffer: screen)
}

pub fn len(s: String) -> Int {
  string.length(s)
}

/// Text centred in a width starting at `x`.
pub fn centred(frame: Frame, x: Int, w: Int, y: Int, s: String, ink: Ink) {
  text(frame, x + { w - len(s) } / 2, y, s, ink)
}

/// Break text into lines no wider than `w`.
pub fn wrap(s: String, w: Int) -> List(String) {
  string.split(s, " ")
  |> list.fold([], fn(lines, word) {
    case lines {
      [] -> [word]
      [current, ..rest] ->
        case len(current) + 1 + len(word) > w {
          True -> [word, current, ..rest]
          False -> [current <> " " <> word, ..rest]
        }
    }
  })
  |> list.reverse
}

/// Wrapped text, returning the frame and the rows it took.
pub fn paragraph(frame: Frame, x, y, w, s: String, ink: Ink) -> #(Frame, Int) {
  let lines = wrap(s, w)
  let frame =
    list.index_fold(lines, frame, fn(frame, line, i) {
      text(frame, x, y + i, line, ink)
    })
  #(frame, list.length(lines))
}

// --- Boxes ------------------------------------------------------------------

/// A panel with a border, filled with `fill`.
pub fn panel(frame: Frame, x, y, w, h, border: Border, line: Rgb, fill: Rgb) {
  let frame = case border {
    design.Lifted ->
      frame
      |> scrim(x + 1, y + h, w, 1, frame.design.ink, 0.12)
      |> scrim(x + w, y + 1, 2, h, frame.design.ink, 0.12)
    _ -> frame
  }
  let frame = fill_rect(frame, x, y, w, h, fill)
  case border {
    design.Lifted -> frame
    design.Solid -> solid(frame, x, y, w, h, line, fill)
    _ -> lines(frame, x, y, w, h, border, line, fill)
  }
}

fn fill_rect(frame, x, y, w, h, color) {
  fill(frame, x, y, w, h, color)
}

fn lines(frame: Frame, x, y, w, h, border: Border, line: Rgb, bg: Rgb) {
  let #(tl, tr, bl, br, horizontal, vertical) = case border {
    design.Rounded -> #("╭", "╮", "╰", "╯", "─", "│")
    design.Double -> #("╔", "╗", "╚", "╝", "═", "║")
    design.Heavy -> #("┏", "┓", "┗", "┛", "━", "┃")
    _ -> #("┌", "┐", "└", "┘", "─", "│")
  }
  let screen =
    canvas.each(frame.buffer, geometry.rect_new(x, y, w, h), fn(i, j, _) {
      let top = j == 0
      let bottom = j == h - 1
      let left = i == 0
      let right = i == w - 1
      let symbol = case top, bottom, left, right {
        True, _, True, _ -> Ok(tl)
        True, _, _, True -> Ok(tr)
        _, True, True, _ -> Ok(bl)
        _, True, _, True -> Ok(br)
        True, _, _, _ | _, True, _, _ -> Ok(horizontal)
        _, _, True, _ | _, _, _, True -> Ok(vertical)
        _, _, _, _ -> Error(Nil)
      }
      case symbol {
        Ok(s) -> Ok(cell(s, line, bg, style.none()))
        Error(Nil) -> Error(Nil)
      }
    })
  Frame(..frame, buffer: screen)
}

fn solid(frame: Frame, x, y, w, h, line: Rgb, bg: Rgb) {
  let screen =
    canvas.each(frame.buffer, geometry.rect_new(x, y, w, h), fn(i, j, _) {
      let top = j == 0
      let bottom = j == h - 1
      let left = i == 0
      let right = i == w - 1
      let symbol = case top, bottom, left, right {
        True, _, True, _ | True, _, _, True -> Ok("▀")
        _, True, True, _ | _, True, _, True -> Ok("▄")
        True, _, _, _ -> Ok("▀")
        _, True, _, _ -> Ok("▄")
        _, _, True, _ -> Ok("▌")
        _, _, _, True -> Ok("▐")
        _, _, _, _ -> Error(Nil)
      }
      case symbol {
        Ok(s) -> Ok(cell(s, line, bg, style.none()))
        Error(Nil) -> Error(Nil)
      }
    })
  Frame(..frame, buffer: screen)
}

/// A panel in the design's own style.
pub fn card(frame: Frame, x, y, w, h) -> Frame {
  let d = frame.design
  panel(frame, x, y, w, h, d.border, d.line, d.panel)
}

/// A line across a card at row `y`, joined to the card's sides at `x` and `x + w - 1`.
pub fn divider(frame: Frame, x, y, w) -> Frame {
  let d = frame.design
  let #(left, right, line) = case d.border {
    design.Double -> #("╟", "╢", "─")
    design.Heavy -> #("┠", "┨", "─")
    design.Lifted | design.Solid -> #("─", "─", "─")
    _ -> #("├", "┤", "─")
  }
  text(
    frame,
    x,
    y,
    left <> string.repeat(line, w - 2) <> right,
    Ink(d.line, Some(d.panel), False, False),
  )
}

/// A horizontal rule.
pub fn rule(frame: Frame, x, y, w, color: Rgb) -> Frame {
  text(frame, x, y, string.repeat("─", w), ink(color))
}

// --- Controls ---------------------------------------------------------------

pub type Kind {
  Primary
  Secondary
  Quiet
}

/// Cells a button with a label is wide.
pub fn button_width(label: String) -> Int {
  len(label) + 4
}

/// A button, returning the frame and its width. A focused button is marked with arrows.
pub fn button(
  frame: Frame,
  x: Int,
  y: Int,
  label: String,
  kind: Kind,
  focused: Bool,
  action: Action,
) -> #(Frame, Int) {
  let d = frame.design
  let label = case focused {
    True -> "▸ " <> label <> " ◂"
    False -> "  " <> label <> "  "
  }
  let w = len(label)
  let ink = case kind {
    Primary -> ink(d.on_accent) |> on(d.accent) |> bold
    Secondary -> ink(d.ink) |> on(d.field) |> bold
    Quiet -> ink(d.accent) |> underlined
  }
  let ink = case kind, focused {
    Quiet, True -> Ink(..ink, bold: True)
    _, _ -> ink
  }
  let frame = case kind {
    // Only the words of a link are underlined, not the room around them.
    Quiet ->
      frame
      |> text(x, y, string.slice(label, 0, 2), Ink(..ink, underline: False))
      |> text(x + 2, y, string.slice(label, 2, w - 4), ink)
      |> text(
        x + w - 2,
        y,
        string.slice(label, w - 2, 2),
        Ink(..ink, underline: False),
      )
    _ -> text(frame, x, y, label, ink)
  }
  #(hot(frame, x, y, w, 1, action), w)
}

/// A labelled text field two rows tall, the label above the input.
pub fn field(
  frame: Frame,
  x x: Int,
  y y: Int,
  w w: Int,
  label label: String,
  value value: String,
  secret secret: Bool,
  focused focused: Bool,
  placeholder placeholder: String,
  action action: Action,
) -> Frame {
  let d = frame.design
  let shown = case secret {
    True -> string.repeat("•", len(value))
    False -> value
  }
  let shown = case len(shown) > w - 3 {
    True -> string.drop_start(shown, len(shown) - { w - 3 })
    False -> shown
  }
  let label_ink = case focused {
    True -> ink(d.accent) |> bold
    False -> ink(d.muted)
  }
  let box = case focused {
    True -> canvas.mix(d.field, d.accent, 0.12)
    False -> d.field
  }
  let frame =
    frame
    |> text(x, y, label, label_ink)
    |> fill(x, y + 1, w, 1, box)
    |> text(
      x,
      y + 1,
      "▎",
      ink(case focused {
        True -> d.accent
        False -> d.line
      }),
    )
  let frame = case value, focused {
    "", False ->
      text(
        frame,
        x + 2,
        y + 1,
        placeholder,
        ink(canvas.mix(d.muted, box, 0.35)),
      )
    _, _ -> text(frame, x + 2, y + 1, shown, ink(d.ink))
  }
  let frame = case focused {
    True ->
      text(frame, x + 2 + len(shown), y + 1, " ", ink(d.ink) |> on(d.accent))
    False -> frame
  }
  hot(frame, x, y, w, 2, action)
}

/// A key and what it does, for hint lines.
pub fn keys(
  frame: Frame,
  x: Int,
  y: Int,
  entries: List(#(String, String)),
  key_ink: Ink,
  label_ink: Ink,
) -> Frame {
  list.fold(entries, #(frame, x), fn(acc, entry) {
    let #(frame, x) = acc
    let frame =
      frame
      |> text(x, y, entry.0, key_ink)
      |> text(x + len(entry.0) + 1, y, entry.1, label_ink)
    #(frame, x + len(entry.0) + len(entry.1) + 3)
  }).0
}

// --- Pictures ---------------------------------------------------------------

/// Draw a picture into a rectangle of cells.
pub fn picture(
  frame: Frame,
  x,
  y,
  w,
  h,
  shapes: List(Shape),
  view: View,
) -> Frame {
  let d = frame.design
  let screen =
    canvas.draw(
      frame.buffer,
      geometry.rect_new(x, y, w, h),
      shapes,
      view,
      d.page,
      d.grain,
    )
  Frame(..frame, buffer: screen)
}

/// Large lettering filled with a gradient, returning the frame and its width in cells.
pub fn letters(
  frame: Frame,
  x,
  y,
  s: String,
  size: Int,
  stops: List(Rgb),
) -> #(Frame, Int) {
  let screen =
    canvas.letters(
      frame.buffer,
      x,
      y,
      s,
      size,
      canvas.linear(stops, 90.0),
      frame.design.page,
    )
  #(Frame(..frame, buffer: screen), canvas.text_width(s) * size)
}

/// Rows each line of lettering takes at a size.
pub fn letters_height(size: Int) -> Int {
  { 7 * size + 1 } / 2
}

/// A swatch of gradient, as a tile of a design's colours.
pub fn swatch(
  frame: Frame,
  x,
  y,
  w,
  h,
  fill: canvas.Fill,
  edges: canvas.Edges,
) -> Frame {
  picture(
    frame,
    x,
    y,
    w,
    h,
    [
      canvas.tile(
        x: 0.0,
        y: 0.0,
        w: int.to_float(w * 10),
        h: int.to_float(h * 20),
        fill:,
        edges:,
        top: 0.0,
        bottom: 0.0,
      ),
    ],
    canvas.View(0.0, 0.0, int.to_float(w * 10), int.to_float(h * 20)),
  )
}
