//// Everything that stops a program from parsing, with what to write instead.
////
//// The parser stops at the first token it can not use. Where there is a clear way to correct
//// the program `explain` gives the edits. These are applied to carry on and find the next
//// mistake, so that one message is enough to correct all of them.

import eyg/parser/explain.{type Diagnostic, type Edit, type Label}
import eyg/parser/lexer
import eyg/parser/location
import eyg/parser/parser
import eyg/parser/token
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// A program is corrected one mistake at a time, stop looking after this many.
const limit = 50

/// The program with its corrections, as slices of the original and the text added to it.
/// This is used to find the original position of anything in the corrected program.
type Piece {
  Kept(start: Int, end: Int)
  Added(text: String, at: Int)
}

/// All the mistakes in a program, starting with the reason it did not parse.
/// Positions are of the source as it was written.
pub fn collect(reason: parser.Reason, source: String) -> List(Diagnostic) {
  let #(diagnostics, _) = correct(reason, source)
  diagnostics
}

/// The mistakes in a program and, if each has a correction, the corrected program.
pub fn correct(
  reason: parser.Reason,
  source: String,
) -> #(List(Diagnostic), Option(String)) {
  let pieces = [Kept(0, location.byte_size(source))]
  loop(reason, source, pieces, source, limit, [])
}

fn loop(reason, source, pieces, current, remaining, acc) {
  let found = explain.explain(reason, current)
  // That a program ends with a binding is only useful to know if nothing else is wrong.
  let acc = case found.edits, acc {
    [], [_, ..] if reason == parser.UnexpectEnd -> acc
    _, _ -> [to_original(found, pieces), ..acc]
  }
  case found.edits {
    [] -> #(list.reverse(acc), None)
    edits -> {
      let pieces = list.fold_right(edits, pieces, apply)
      let corrected = text(pieces, source)
      case parse(corrected) {
        Ok(Nil) -> #(list.reverse(acc), Some(corrected))
        Error(_) if remaining == 0 || corrected == current -> #(
          list.reverse(acc),
          None,
        )
        Error(reason) ->
          loop(reason, source, pieces, corrected, remaining - 1, acc)
      }
    }
  }
}

fn parse(source) {
  let tokens = lexer.lex(source) |> token.drop_whitespace |> token.drop_comments
  use #(_, rest) <- result.try(parser.expression(tokens))
  case rest {
    [] -> Ok(Nil)
    [#(token, at), ..] -> Error(parser.TrailingTokens(token, at))
  }
}

/// Edits are in order so they are applied from the last one, which keeps positions correct.
fn apply(pieces, edit: Edit) {
  let #(before, after) = split(pieces, edit.start, [])
  let at = case after, list.last(before) {
    [Kept(start:, ..), ..], _ -> start
    [Added(at:, ..), ..], _ -> at
    [], Ok(Kept(end:, ..)) -> end
    [], Ok(Added(at:, ..)) -> at
    [], Error(Nil) -> 0
  }
  let #(_, after) = split(after, edit.end - edit.start, [])
  case edit.text {
    "" -> list.append(before, after)
    text -> list.append(before, [Added(text:, at:), ..after])
  }
}

fn split(pieces, offset, before) {
  case pieces {
    [] -> #(list.reverse(before), [])
    _ if offset <= 0 -> #(list.reverse(before), pieces)
    [piece, ..rest] -> {
      let size = size(piece)
      case piece {
        _ if offset >= size -> split(rest, offset - size, [piece, ..before])
        Kept(start:, end:) -> #(
          list.reverse([Kept(start, start + offset), ..before]),
          [Kept(start + offset, end), ..rest],
        )
        Added(text:, at:) -> #(
          list.reverse([Added(explain.slice(text, 0, offset), at), ..before]),
          [Added(explain.slice(text, offset, size), at), ..rest],
        )
      }
    }
  }
}

fn size(piece) {
  case piece {
    Kept(start:, end:) -> end - start
    Added(text:, ..) -> location.byte_size(text)
  }
}

fn text(pieces, source) {
  list.map(pieces, fn(piece) {
    case piece {
      Kept(start:, end:) -> explain.slice(source, start, end)
      Added(text:, ..) -> text
    }
  })
  |> string.concat
}

fn original(pieces, position) {
  case pieces {
    [] -> 0
    [Kept(start:, end:)] -> int.min(start + position, end)
    [Added(at:, ..)] -> at
    [piece, ..rest] ->
      case position < size(piece), piece {
        True, Kept(start:, ..) -> start + position
        True, Added(at:, ..) -> at
        False, _ -> original(rest, position - size(piece))
      }
  }
}

fn to_original(diagnostic: Diagnostic, pieces) {
  let labels =
    list.map(diagnostic.labels, fn(label) {
      let start = original(pieces, label.start)
      // The end is not part of the label, it can be in the next piece.
      let end = original(pieces, int.max(label.start, label.end - 1)) + 1
      explain.Label(..label, start:, end: int.max(start, end))
    })
  explain.Diagnostic(..diagnostic, labels:)
}

// Render

/// Kinds of mistake to show, and places to show for each one.
const shown_kinds = 8

const shown_places = 5

/// The same mistake in many places is explained once.
pub fn render(diagnostics: List(Diagnostic), source: String) -> String {
  let groups =
    list.fold(diagnostics, [], fn(groups, diagnostic) {
      let diagnostic: Diagnostic = diagnostic
      case list.key_pop(groups, diagnostic.title) {
        Ok(#(found, groups)) ->
          list.append(groups, [#(diagnostic.title, [diagnostic, ..found])])
        Error(Nil) -> list.append(groups, [#(diagnostic.title, [diagnostic])])
      }
    })
    |> list.map(fn(group) { #(group.0, list.reverse(group.1)) })
    |> list.sort(fn(a, b) { int.compare(first_position(a), first_position(b)) })
  let lines = location.lines(source)
  let rendered =
    list.take(groups, shown_kinds)
    |> list.map(render_group(_, lines))
  let hidden = list.length(groups) - shown_kinds
  case hidden > 0 {
    True ->
      list.append(rendered, [
        "and " <> int.to_string(hidden) <> " more kinds of mistake",
      ])
    False -> rendered
  }
  |> string.join("\n\n")
}

fn first_position(group: #(String, List(Diagnostic))) {
  case group.1 {
    [explain.Diagnostic(labels: [label, ..], ..), ..] -> label.start
    _ -> 0
  }
}

fn render_group(group, lines) {
  let #(title, diagnostics) = group
  let shown = list.take(diagnostics, shown_places)
  let places =
    list.flat_map(shown, fn(diagnostic: Diagnostic) {
      render_labels(diagnostic.labels, lines)
    })
  let hidden = list.length(diagnostics) - list.length(shown)
  let more = case hidden > 0 {
    True if hidden == 1 -> ["and in 1 more place"]
    True -> ["and in " <> int.to_string(hidden) <> " more places"]
    False -> []
  }
  let help = case
    list.find_map(diagnostics, fn(diagnostic: Diagnostic) {
      option.to_result(diagnostic.help, Nil)
    })
  {
    Ok(explain.Write(code)) -> ["help: write", ..indented(code)]
    Ok(explain.Exists(names)) -> ["help: these exist", ..indented(names)]
    Error(Nil) -> []
  }
  list.flatten([["error: " <> title], places, more, help])
  |> string.join("\n")
}

fn indented(text) {
  string.split(text, "\n") |> list.map(fn(line) { "  " <> line })
}

/// Longer lines are cut so that the place is visible and the message stays small.
const line_width = 100

/// The first label is where the mistake is, others show what it belongs to.
fn render_labels(labels: List(Label), lines) {
  let marks =
    list.index_map(labels, fn(label, index) {
      let mark = case index {
        0 -> "^"
        _ -> "-"
      }
      #(mark, label)
    })
    |> list.sort(fn(a, b) { int.compare({ a.1 }.start, { b.1 }.start) })
  let #(_, rendered) =
    list.fold(marks, #("", []), fn(acc, entry) {
      let #(shown, rendered) = acc
      let #(mark, label) = entry
      let #(number, line, start) = location.line_at(lines, label.start)
      let before = explain.slice(line, 0, label.start - start)
      let covered = explain.slice(line, label.start - start, label.end - start)
      let after = string.drop_start(line, string.length(before <> covered))
      let #(line, column) = cut(before, covered, after)
      let width = int.min(string.length(covered), line_width - column)
      let marked =
        "    | "
        <> string.repeat(" ", column)
        <> string.repeat(mark, int.max(1, width))
        <> " "
        <> label.text
        |> string.trim_end
      let line =
        string.pad_start(int.to_string(number), 3, " ")
        <> " | "
        <> string.trim_end(line)
      let rendered = case line == shown {
        True -> [marked, ..rendered]
        False -> [marked, line, ..rendered]
      }
      #(line, rendered)
    })
  list.reverse(rendered)
}

/// The part of a line to show and the column that the label starts at.
fn cut(before, covered, after) {
  let column = string.length(before)
  let line = before <> covered <> after
  case string.length(line) <= line_width {
    True -> #(line, column)
    False -> {
      let drop = int.max(0, column - line_width / 2)
      let start = case drop > 0 {
        True -> "..." <> string.drop_start(before, drop + 3)
        False -> before
      }
      let line = start <> covered <> after
      case string.length(line) > line_width {
        True -> #(
          string.slice(line, 0, line_width) <> "...",
          string.length(start),
        )
        False -> #(line, string.length(start))
      }
    }
  }
}
