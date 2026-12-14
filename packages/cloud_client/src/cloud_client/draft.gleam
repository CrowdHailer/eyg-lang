//// What is being written, a message in a chat or code for a terminal.
////
//// Text is written in a text area, with the motions of `morph/terminal/textarea`, and code is highlighted.
//// Shift and enter starts a new line and enter sends the draft.
//// Pasted text is inserted at the cursor.

import etui/span
import morph/terminal
import morph/terminal/textarea.{type Textarea}

pub type Draft {
  Message(text: Textarea)
  Code(text: Textarea)
}

/// What is sent when a draft is finished.
pub type Sent {
  /// Code for a terminal.
  Ran(String)
  /// A message for a chat.
  Said(String)
}

pub type Outcome {
  Edited(Draft)
  Send(Sent, Draft)
  /// The key does nothing to the draft, such as escape when nothing is being typed.
  Unhandled
}

pub fn message() -> Draft {
  Message(textarea.new())
}

pub fn code() -> Draft {
  Code(textarea.new())
}

pub fn key(draft: Draft, key: String) -> Outcome {
  case key {
    "enter" ->
      case textarea.is_empty(draft.text) {
        True -> Unhandled
        False -> {
          let value = textarea.value(draft.text)
          let sent = case draft {
            Message(..) -> Said(value)
            Code(..) -> Ran(value)
          }
          Send(sent, with_text(draft, textarea.new()))
        }
      }
    "esc" -> Unhandled
    _ ->
      case textarea.key(draft.text, key) {
        Ok(text) -> Edited(with_text(draft, text))
        Error(Nil) -> Unhandled
      }
  }
}

/// Add pasted text to the draft.
pub fn paste(draft: Draft, text: String) -> Draft {
  with_text(draft, textarea.insert(draft.text, text))
}

fn with_text(draft, text) {
  case draft {
    Message(..) -> Message(text)
    Code(..) -> Code(text)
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
    Code(text) -> textarea.lines(text, terminal.highlight, width, active)
    Message(text) -> textarea.lines(text, textarea.plain, width, active)
  }
}

/// Nothing has been written.
pub fn is_empty(draft: Draft) -> Bool {
  textarea.is_empty(draft.text)
}

/// Code sent before, written into a draft to edit and send it again.
pub fn recall(code: String) -> Draft {
  Code(textarea.from_string(code))
}
