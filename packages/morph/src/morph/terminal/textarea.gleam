//// Multi-line text input for a terminal, on etui's textarea.
////
//// Keys are named as etui names them, with `ctrl+`, `alt+` or `shift+` in front.
//// Arrows, home and end move, with ctrl or alt arrows move by word and ctrl home and end go to the start or end.
//// Backspace and delete remove a character, with ctrl or alt a word, ctrl+u and ctrl+k to the start or end of the line.
//// Shift and enter starts a new line, shift with a motion moves the same as without it.
//// Lines are wrapped to the width they are drawn in and coloured by a highlighter.
//// Tabs occupy one blank cell and are kept as tabs in the text.

import etui/keys
import etui/span
import etui/style
import etui/text
import etui/widgets/textarea as ta
import gleam/int
import gleam/list
import gleam/string

pub type Textarea =
  ta.TextAreaState

pub fn new() -> Textarea {
  ta.state_new()
}

/// The text with the cursor at the end.
pub fn from_string(text: String) -> Textarea {
  let lines = string.split(text, "\n")
  let assert Ok(last) = list.last(lines)
  ta.TextAreaState(
    lines:,
    cursor_x: text.cell_width(display(last)),
    cursor_y: list.length(lines) - 1,
  )
}

pub fn value(state: Textarea) -> String {
  ta.value(state)
}

pub fn is_empty(state: Textarea) -> Bool {
  string.trim(value(state)) == ""
}

/// Apply a key, an error if the key does not edit or move in text.
pub fn key(state: Textarea, key: String) -> Result(Textarea, Nil) {
  let keys.KeyEvent(code, keys.Modifiers(ctrl:, alt:, shift:)) = keys.parse(key)
  case code, ctrl, alt {
    keys.Left, False, False -> Ok(move(state, ta.move_cursor_left))
    keys.Right, False, False -> Ok(move(state, ta.move_cursor_right))
    keys.Up, False, False -> Ok(move(state, ta.move_cursor_up))
    keys.Down, False, False -> Ok(move(state, ta.move_cursor_down))
    keys.Home, False, False -> Ok(ta.move_to_line_start(state))
    keys.End, False, False -> Ok(move(state, ta.move_to_line_end))
    keys.Home, True, False ->
      Ok(ta.TextAreaState(..state, cursor_x: 0, cursor_y: 0))
    keys.End, True, False -> Ok(from_string(value(state)))
    keys.Left, True, False | keys.Left, False, True ->
      Ok(edit(state, word_left))
    keys.Right, True, False | keys.Right, False, True ->
      Ok(edit(state, word_right))
    keys.Backspace, False, False if state.cursor_x == 0 && state.cursor_y == 0 ->
      Ok(state)
    keys.Backspace, False, False ->
      Ok(move(state, ta.move_cursor_left) |> edit(delete_forward))
    keys.Delete, False, False -> Ok(edit(state, delete_forward))
    keys.Backspace, True, False
    | keys.Backspace, False, True
    | keys.Char("w"), True, False
      if !shift
    -> Ok(edit(state, fn(c) { Cursor(..c, before: drop_word(c.before)) }))
    keys.Delete, True, False | keys.Delete, False, True if !shift ->
      Ok(edit(state, fn(c) { Cursor(..c, after: skip_word(c.after)) }))
    keys.Char("u"), True, False if !shift ->
      Ok(edit(state, fn(c) { Cursor(..c, before: "") }))
    keys.Char("k"), True, False if !shift ->
      Ok(edit(state, fn(c) { Cursor(..c, after: "") }))
    keys.Enter, False, False if shift -> Ok(insert(state, "\n"))
    keys.Char(char), False, False -> Ok(insert(state, char))
    _, _, _ -> Error(Nil)
  }
}

// etui treats a raw tab as zero cells. Measure and draw a space in its place.
fn display(line: String) -> String {
  string.replace(line, "\t", " ")
}

// A single motion only needs the current line and its neighbours. Keep the
// cursor position from etui, but edit the original text, including its tabs.
fn move(state: Textarea, motion: fn(Textarea) -> Textarea) -> Textarea {
  let top = int.max(0, state.cursor_y - 1)
  let lines = state.lines |> list.drop(top) |> list.take(3) |> list.map(display)
  let moved =
    motion(ta.TextAreaState(lines, state.cursor_x, state.cursor_y - top))
  ta.TextAreaState(..moved, lines: state.lines, cursor_y: top + moved.cursor_y)
}

/// Insert text at the cursor, newlines in it start new lines.
pub fn insert(state: Textarea, inserted: String) -> Textarea {
  let inserted = string.replace(inserted, "\r\n", "\n")
  use cursor <- edit(state)
  case string.split(cursor.before <> inserted, "\n") |> list.reverse {
    [last, ..lines] ->
      Cursor(
        ..cursor,
        above: list.append(cursor.above, list.reverse(lines)),
        before: last,
      )
    [] -> cursor
  }
}

// The text around the cursor: whole lines above and below it, and its line either side of it.
type Cursor {
  Cursor(
    above: List(String),
    before: String,
    after: String,
    below: List(String),
  )
}

fn edit(state: Textarea, change: fn(Cursor) -> Cursor) -> Textarea {
  let #(above, rest) = list.split(state.lines, state.cursor_y)
  let #(line, below) = case rest {
    [line, ..below] -> #(line, below)
    [] -> #("", [])
  }
  let prefix = text.truncate(display(line), state.cursor_x, "")
  let #(before, after) = list.split(text.graphemes(line), string.length(prefix))
  let Cursor(above:, before:, after:, below:) =
    change(Cursor(above, string.concat(before), string.concat(after), below))
  ta.TextAreaState(
    lines: list.flatten([above, [before <> after], below]),
    cursor_x: text.cell_width(display(before)),
    cursor_y: list.length(above),
  )
}

// At the start of a line a word motion carries on in the line before.
fn word_left(cursor: Cursor) {
  case cursor.before, list.reverse(cursor.above) {
    "", [] -> cursor
    "", [previous, ..above] ->
      Cursor(above: list.reverse(above), before: previous, after: "", below: [
        cursor.after,
        ..cursor.below
      ])
      |> word_left
    before, _ -> {
      let kept = drop_word(before)
      let moved = string.drop_start(before, string.length(kept))
      Cursor(..cursor, before: kept, after: moved <> cursor.after)
    }
  }
}

// At the end of a line a word motion carries on in the next line.
fn word_right(cursor: Cursor) {
  case cursor.after, cursor.below {
    "", [] -> cursor
    "", [next, ..below] ->
      Cursor(
        above: list.append(cursor.above, [cursor.before]),
        before: "",
        after: next,
        below:,
      )
      |> word_right
    after, _ -> {
      let rest = skip_word(after)
      let moved = string.drop_end(after, string.length(rest))
      Cursor(..cursor, before: cursor.before <> moved, after: rest)
    }
  }
}

fn delete_forward(cursor: Cursor) {
  case string.pop_grapheme(cursor.after), cursor.below {
    Ok(#(_, after)), _ -> Cursor(..cursor, after:)
    Error(Nil), [next, ..below] -> Cursor(..cursor, after: next, below:)
    Error(Nil), [] -> cursor
  }
}

// The text without the word at its end, and any spaces or punctuation after that word.
fn drop_word(text: String) -> String {
  string.to_graphemes(text)
  |> list.reverse
  |> list.drop_while(fn(g) { !word(g) })
  |> list.drop_while(word)
  |> list.reverse
  |> string.concat
}

// The text after the word at its start, and any spaces or punctuation before that word.
fn skip_word(text: String) -> String {
  string.to_graphemes(text)
  |> list.drop_while(fn(g) { !word(g) })
  |> list.drop_while(word)
  |> string.concat
}

// Letters, digits and underscores are part of a word.
fn word(grapheme: String) -> Bool {
  grapheme == "_"
  || string.contains("0123456789", grapheme)
  || string.lowercase(grapheme) != string.uppercase(grapheme)
}

/// The lines of text as they are drawn `width` cells wide, and the row the cursor is on.
/// `highlight` colours the whole text, giving spans for each of its lines.
/// The cursor is drawn when the text is `active`.
pub fn lines(
  state: Textarea,
  highlight: fn(String) -> List(List(span.Span)),
  width: Int,
  active: Bool,
) -> #(List(span.Line), Int) {
  let width = int.max(1, width)
  let highlighted = highlight(value(state))
  let rows =
    list.index_map(highlighted, fn(spans, y) {
      let spans = case active && y == state.cursor_y {
        True -> with_cursor(spans, state.cursor_x)
        False -> spans
      }
      rows(cells(spans), width)
    })
  // The row of the cursor's line that holds the cell at the cursor.
  let within = case list.drop(rows, state.cursor_y) {
    [line, ..] -> row_of(line, state.cursor_x, 0)
    [] -> 0
  }
  let cursor_row =
    list.take(rows, state.cursor_y)
    |> list.map(list.length)
    |> int.sum
    |> int.add(within)
  #(
    list.flatten(rows) |> list.map(fn(row) { span.line_new(join(row)) }),
    cursor_row,
  )
}

fn row_of(rows, x, row) {
  case rows {
    [first, _, ..] ->
      case x < list.length(first) {
        True -> row
        False -> row_of(list.drop(rows, 1), x - list.length(first), row + 1)
      }
    _ -> row
  }
}

// Reverse the cell at the cursor, a space after the end of the line.
fn with_cursor(spans: List(span.Span), x: Int) -> List(span.Span) {
  let cells = cells(spans)
  let #(before, at) = list.split(cells, x)
  let #(cursor, after) = case at {
    [#(g, style), ..after] -> #(
      #(g, style.add_modifier(style, style.reverse())),
      after,
    )
    [] -> #(#(" ", style.reversed()), [])
  }
  join(list.flatten([before, [cursor], after]))
}

// The graphemes of spans with their style, a wide grapheme is followed by an empty cell.
fn cells(spans: List(span.Span)) {
  list.flat_map(spans, fn(span) {
    text.graphemes(display(span.content))
    |> list.flat_map(fn(g) {
      case text.grapheme_cell_width(g) {
        2 -> [#(g, span.style), #("", span.style)]
        _ -> [#(g, span.style)]
      }
    })
  })
}

fn join(cells) -> List(span.Span) {
  list.fold(cells, [], fn(spans, cell) {
    let #(g, style) = cell
    case spans {
      [span.Span(content:, style: previous, ..), ..rest] if previous == style -> [
        span.span_styled(content <> g, style),
        ..rest
      ]
      _ -> [span.span_styled(g, style), ..spans]
    }
  })
  |> list.reverse
}

/// Spans as lines at most `width` cells wide, broken after the last space that fits,
/// or between graphemes when a word is wider than a line.
/// A grapheme wider than the whole line gets a row to itself.
pub fn wrap(spans: List(span.Span), width: Int) -> List(span.Line) {
  rows(cells(spans), int.max(1, width))
  |> list.map(fn(row) { span.line_new(join(row)) })
}

fn rows(cells, width) {
  case cells {
    [] -> [[]]
    _ -> do_rows(cells, width, [])
  }
}

fn do_rows(cells, width, acc) {
  case list.split(cells, width) {
    #([], []) -> list.reverse(acc)
    #(row, []) -> list.reverse([row, ..acc])
    #(head, rest) -> {
      let #(row, rest) = case last_space(head, 0, 0), rest {
        // Never start a row with the second cell of a wide grapheme.
        0, [#("", _), ..] if width == 1 -> list.split(cells, 2)
        0, [#("", _), ..] -> list.split(cells, width - 1)
        0, _ -> #(head, rest)
        after, _ -> list.split(cells, after)
      }
      do_rows(rest, width, [row, ..acc])
    }
  }
}

// The number of cells up to and including the last space, zero without one.
fn last_space(cells, index, found) {
  case cells {
    [] -> found
    [#(" ", _), ..rest] -> last_space(rest, index + 1, index + 1)
    [_, ..rest] -> last_space(rest, index + 1, found)
  }
}

/// Text without highlighting.
pub fn plain(text: String) -> List(List(span.Span)) {
  string.split(text, "\n") |> list.map(fn(line) { [span.span_plain(line)] })
}
