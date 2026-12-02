//// What is being written, a message in a chat or a program in a terminal.
////
//// Text is written in a text area, with the motions of `morph/terminal/textarea`, and program text is highlighted.
//// A program is written as EYG text or with the structural editor, tab switches between them and both drafts are kept.
//// Shift and enter starts a new line and enter sends the draft.
//// Pasted text is inserted at the cursor, in the structural editor it replaces the expression in focus.

import cloud_client/editor
import etui/span
import eyg/ir/tree as ir
import gleam/int
import gleam/list
import gleam/option.{None}
import morph/terminal
import morph/terminal/textarea.{type Textarea}

/// What is sent to a terminal, code or a program built in the structural editor.
pub type Input {
  Code(String)
  Program(ir.Node(Nil))
}

pub type Draft {
  Message(text: Textarea)
  Written(text: Textarea, editor: editor.Editor, structured: Bool)
}

/// What is sent when a draft is finished.
pub type Sent {
  /// A program for a terminal.
  Ran(Input)
  /// A message for a chat.
  Said(String)
}

pub type Outcome {
  Edited(Draft)
  Send(Sent, Draft)
  Problem(String)
  /// The key does nothing to the draft, such as escape when nothing is being typed.
  Unhandled
}

pub fn message() -> Draft {
  Message(textarea.new())
}

pub fn program() -> Draft {
  Written(textarea.new(), editor.new(), False)
}

/// Handle a key, `files` are the files of the box, offered when importing one.
pub fn key(draft: Draft, key: String, files: List(String)) -> Outcome {
  case draft, key {
    Written(structured: True, editor: edited, ..), _
      if edited.input == None && key == "tab"
    -> Edited(Written(..draft, structured: False))
    Written(structured: False, ..), "tab" ->
      Edited(Written(..draft, structured: True))
    Written(structured: True, editor: edited, ..), "enter"
      if edited.input == None
    ->
      case editor.program(edited) {
        Ok(program) ->
          Send(Ran(Program(program)), Written(..draft, editor: editor.new()))
        Error(Nil) -> Problem("Write a program first")
      }
    Written(structured: True, editor: edited, ..), "esc"
      if edited.input == None
    -> Unhandled
    Written(structured: True, editor: edited, ..), _ ->
      case editor.key(edited, key, files) {
        Ok(edited) -> Edited(Written(..draft, editor: edited))
        Error(reason) -> Problem(reason)
      }
    Message(text), _ -> typing(text, key, Message, Said)
    Written(text:, ..), _ ->
      typing(text, key, fn(text) { Written(..draft, text:) }, fn(code) {
        Ran(Code(code))
      })
  }
}

fn typing(text, key, update, input) {
  case key {
    "enter" ->
      case textarea.is_empty(text) {
        True -> Unhandled
        False -> Send(input(textarea.value(text)), update(textarea.new()))
      }
    "esc" -> Unhandled
    _ ->
      case textarea.key(text, key) {
        Ok(text) -> Edited(update(text))
        Error(Nil) -> Unhandled
      }
  }
}

/// Add pasted text to the draft.
pub fn paste(draft: Draft, text: String) -> Outcome {
  case draft {
    Message(current) -> Edited(Message(textarea.insert(current, text)))
    Written(structured: False, ..) ->
      Edited(Written(..draft, text: textarea.insert(draft.text, text)))
    Written(editor: edited, ..) ->
      case editor.paste(edited, text) {
        Ok(edited) -> Edited(Written(..draft, editor: edited))
        Error(reason) -> Problem(reason)
      }
  }
}

/// The lines of the draft as it is shown `width` cells wide, and the row of the cursor.
/// `active` is false while a turn is running.
pub fn lines(
  draft: Draft,
  active: Bool,
  width: Int,
) -> #(List(span.Line), Int) {
  case draft {
    Written(structured: True, editor: edited, ..) -> {
      let lines = editor.lines(edited, active)
      #(lines, int.max(0, list.length(lines) - 1))
    }
    Written(text:, ..) ->
      textarea.lines(text, terminal.highlight, width, active)
    Message(text) -> textarea.lines(text, textarea.plain, width, active)
  }
}

/// Nothing has been written.
pub fn is_empty(draft: Draft) -> Bool {
  case draft {
    Message(text) | Written(text:, structured: False, ..) ->
      textarea.is_empty(text)
    Written(editor: edited, ..) ->
      edited.input == None && editor.program(edited) == Error(Nil)
  }
}

/// Write what was sent before into the draft, to edit and send it again.
/// Code is written as text and a program from the structural editor in the editor.
pub fn recall(draft: Draft, input: Input) -> Draft {
  case draft, input {
    Written(..), Code(source) ->
      Written(..draft, text: textarea.from_string(source), structured: False)
    Written(..), Program(program) ->
      Written(..draft, editor: editor.from_program(program), structured: True)
    _, _ -> draft
  }
}
