//// What the terminal interface shows and what happens in it.

import cloud_client/api
import cloud_client/draft.{type Draft}
import etui/widgets/input
import gleam/option.{type Option}

pub type Model {
  Model(
    session: api.Session,
    // The columns and rows that fit in the window.
    size: #(Int, Int),
    screen: Screen,
    // The screens to go back to, the latest first.
    back: List(Screen),
    status: Status,
    prompt: Option(Prompt),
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
    scroll: Int,
    // Tenths of a second the chat has been replying for, it is read again every half second.
    ticks: Int,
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
  // The model for a new chat in the box, with the organisation's provider.
  ChooseModel(box: api.Box, provider: String, model: String)
  // The name of the box's policy the code of the new chat runs with.
  ChoosePolicy(box: api.Box, provider: String, model: String, policy: String)
  NameSecret(name: String)
  SetSecret(name: String, value: String)
  SignedIn(api.Reply(api.Session))
  SignedOut(api.Reply(Nil))
  BoxesListed(api.Reply(List(api.Box)))
  BoxMade(api.Reply(api.Box))
  Listed(api.Box, api.Reply(List(api.Listed)))
  DirectoryRead(String, api.Reply(#(String, List(api.Entry))))
  FileRead(String, api.Reply(String))
  // The first code sent to a new terminal in the box, with the terminal's id.
  TerminalStarted(String, api.Reply(String))
  TerminalOpened(api.Terminal, String, api.Reply(List(api.Turn)))
  // The turns of a terminal read again, they are dropped once it is left.
  TurnsRead(String, api.Reply(List(api.Turn)))
  Submitted(String, api.Reply(Nil))
  Halted(api.Reply(Nil))
  ProvidersListed(api.Box, api.Reply(List(String)))
  // A new chat in the box started to send its first message, the box and the message.
  ChatStarted(String, String, api.Reply(String))
  // A chat in the box that was opened, with its id and place.
  ChatOpened(String, String, String, api.Reply(api.Conversation))
  // A chat that is open is read again, it is dropped once the chat is left.
  ChatRead(String, api.Reply(api.Conversation))
  MessageSent(String, api.Reply(Nil))
  Poll(String)
  SecretsListed(api.Reply(List(String)))
  SecretChanged(api.Reply(Nil))
}
