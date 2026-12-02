//// What the terminal interface shows and what happens in it.

import cloud_client/api
import cloud_client/draft.{type Draft}
import etui/widgets/input
import gleam/option.{type Option}

pub type Model {
  Model(
    session: api.Session,
    // The version of the box names when they were last listed, a new name is added to it.
    names: Option(Int),
    // The columns and rows that fit in the window.
    size: #(Int, Int),
    screen: Screen,
    // The screens to go back to, the latest first.
    back: List(Screen),
    status: Status,
    prompt: Option(Prompt),
    // Ends the subscription to the terminal that is open.
    unsubscribe: fn() -> Nil,
  )
}

pub type Status {
  Quiet
  Working(String)
  Problem(String)
}

/// A value asked for in a box over the middle of the screen.
pub type Prompt {
  Prompt(
    label: String,
    widget: input.InputWidget,
    editing: input.InputState,
    submit: fn(String) -> Message,
  )
}

pub type Screen {
  SignIn(
    email: input.InputState,
    password: input.InputState,
    // The field being typed in.
    field: Int,
    signing_up: Bool,
  )
  /// The named boxes of the organisation.
  Boxes(boxes: List(api.Box), selected: Int)
  /// The most recent terminals and chats of the organisation.
  Recent(items: List(api.Listed), selected: Int)
  /// The terminals and chats of a box.
  InBox(box: api.Box, items: List(api.Listed), selected: Int)
  /// The files of a box, a directory at a time.
  Files(
    box: api.Box,
    path: String,
    entries: List(api.Entry),
    selected: Int,
    // The file shown beside the directory, its path and contents.
    shown: Option(#(String, String)),
  )
  Terminal(
    terminal: api.Terminal,
    place: String,
    turns: List(api.Turn),
    draft: Draft,
    running: Bool,
    // Lines scrolled back from the end of the log.
    scroll: Int,
    // The earlier submission written into the draft with up, counted back from the latest.
    recalled: Option(Int),
  )
  Chat(
    chat: api.Chat,
    place: String,
    draft: Draft,
    // The thinking and text of the completion that is arriving.
    arriving: #(String, String),
    scroll: Int,
  )
  Secrets(names: List(String), selected: Int)
}

pub type Message {
  Key(String)
  Pasted(String)
  Resized(columns: Int, rows: Int)
  Scrolled(Int)
  Clicked(x: Float, y: Float)
  // What was typed in a prompt.
  MakeBox(name: String)
  CloneBox(id: String, name: String)
  NameSecret(name: String)
  SetSecret(name: String, value: String)
  SignedIn(api.Reply(api.Session))
  SignedOut(api.Reply(Nil))
  BoxesListed(api.Reply(api.Named))
  BoxMade(api.Reply(api.Box))
  BoxOpened(api.Reply(api.Box))
  Listed(Option(api.Box), api.Reply(List(api.Listed)))
  DirectoryRead(String, api.Reply(#(String, List(api.Entry))))
  FileRead(String, api.Reply(String))
  TerminalStarted(String, api.Reply(api.Terminal))
  TerminalOpened(api.Terminal, String, api.Reply(List(api.Turn)))
  // The turns of a terminal read again, they are dropped once it is left.
  TurnsRead(String, api.Reply(List(api.Turn)))
  Submitted(String, api.Reply(api.Turn))
  Halted(api.Reply(Nil))
  Cleared(api.Reply(Nil))
  LlmsListed(api.Box, api.Reply(List(String)))
  ChatStarted(String, api.Reply(String))
  ChatOpened(String, api.Reply(api.Chat))
  // A chat that is open is read again, it is dropped once the chat is left.
  ChatRead(String, api.Reply(api.Chat))
  MessageSent(String, api.Reply(Nil))
  Arrived(String, api.Reply(#(String, String)))
  Poll(String)
  Subscribed(fn() -> Nil)
  // An entry was added to the journal of the terminal.
  Streamed(String)
  SecretsListed(api.Reply(List(String)))
  SecretChanged(api.Reply(Nil))
}
