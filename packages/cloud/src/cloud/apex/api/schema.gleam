//// Laid out similar to how oas_generator would create it, but currently managed by hand

import cloud/storage/data
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import oas/generator/utils

/// Credentials when creating a new user account
pub type EmailAndPassword {
  EmailAndPassword(email: String, password: String)
}

pub fn email_and_password_decoder() -> decode.Decoder(EmailAndPassword) {
  use email <- decode.field("email", decode.string)
  use password <- decode.field("password", decode.string)
  decode.success(EmailAndPassword(email:, password:))
}

pub fn email_and_password_to_json(
  email_and_password: EmailAndPassword,
) -> json.Json {
  let EmailAndPassword(email:, password:) = email_and_password
  json.object([
    #("email", json.string(email)),
    #("password", json.string(password)),
  ])
}

pub type Session {
  Session(user_id: String, token: String)
}

pub fn session_decoder() -> decode.Decoder(Session) {
  use user_id <- decode.field("user_id", decode.string)
  use token <- decode.field("token", decode.string)
  decode.success(Session(user_id:, token:))
}

pub fn session_to_json(session: Session) -> json.Json {
  let Session(user_id:, token:) = session
  json.object([
    #("user_id", json.string(user_id)),
    #("token", json.string(token)),
  ])
}

pub type Account {
  Account(user_id: String, organisations: List(String))
}

pub fn account_decoder() -> decode.Decoder(Account) {
  use user_id <- decode.field("user_id", decode.string)
  use organisations <- decode.field("organisations", decode.list(decode.string))
  decode.success(Account(user_id:, organisations:))
}

pub fn account_to_json(account: Account) -> json.Json {
  let Account(user_id:, organisations:) = account
  json.object([
    #("user_id", json.string(user_id)),
    #("organisations", json.array(organisations, json.string)),
  ])
}

pub type Boxes {
  Boxes(boxes: List(NamedBox))
}

pub fn boxes_decoder() -> decode.Decoder(Boxes) {
  use boxes <- decode.field("boxes", decode.list(named_box_decoder()))
  decode.success(Boxes(boxes:))
}

pub fn boxes_to_json(boxes: Boxes) -> json.Json {
  let Boxes(boxes:) = boxes
  json.object([
    #("boxes", json.array(boxes, named_box_to_json)),
  ])
}

pub type NamedBox {
  NamedBox(
    id: String,
    name: String,
    // If a box is named but with no file system events it will have a NULL seq
    seq: Option(Int),
    root: Option(String),
  )
}

pub fn named_box_decoder() -> decode.Decoder(NamedBox) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use seq <- decode.field("seq", decode.optional(decode.int))
  use root <- decode.field("root", decode.optional(decode.string))
  decode.success(NamedBox(id:, name:, seq:, root:))
}

pub fn named_box_to_json(named_box: NamedBox) -> json.Json {
  let NamedBox(id:, name:, seq:, root:) = named_box
  json.object([
    #("id", json.string(id)),
    #("name", json.string(name)),
    #("seq", case seq {
      option.None -> json.null()
      option.Some(value) -> json.int(value)
    }),
    #("root", case root {
      option.None -> json.null()
      option.Some(value) -> json.string(value)
    }),
  ])
}

pub type CreateBox {
  CreateBox(name: String)
}

pub fn create_box_decoder() -> decode.Decoder(CreateBox) {
  use name <- decode.field("name", decode.string)
  decode.success(CreateBox(name:))
}

pub fn create_box_to_json(create_box: CreateBox) -> json.Json {
  let CreateBox(name:) = create_box
  json.object([
    #("name", json.string(name)),
  ])
}

pub type Revisions {
  Revisions(revisions: List(data.Revision))
}

pub fn revisions_decoder() -> decode.Decoder(Revisions) {
  use revisions <- decode.field("revisions", decode.list(revision_decoder()))
  decode.success(Revisions(revisions:))
}

pub fn revisions_to_json(revisions: Revisions) -> json.Json {
  let Revisions(revisions:) = revisions
  json.object([
    #("revisions", json.array(revisions, revision_to_json)),
  ])
}

pub fn revision_decoder() -> decode.Decoder(data.Revision) {
  use seq <- decode.field("seq", decode.int)
  use root <- decode.field("root", decode.string)
  decode.success(data.Revision(seq:, root:))
}

pub fn revision_to_json(revision: data.Revision) -> json.Json {
  let data.Revision(seq:, root:) = revision
  json.object([
    #("seq", json.int(seq)),
    #("root", json.string(root)),
  ])
}

/// The names of an organisation's secrets.
pub type Secrets {
  Secrets(names: List(String))
}

pub fn secrets_decoder() -> decode.Decoder(Secrets) {
  use names <- decode.field("names", decode.list(decode.string))
  decode.success(Secrets(names:))
}

pub fn secrets_to_json(secrets: Secrets) -> json.Json {
  let Secrets(names:) = secrets
  json.object([#("names", json.array(names, json.string))])
}

/// Code as text, or a program built rather than written as DAG-JSON.
pub type Submission {
  Code(code: String)
  Program(program: ir.Node(Nil))
}

pub fn submission_decoder() -> decode.Decoder(Submission) {
  decode.one_of(decode.at(["code"], decode.string) |> decode.map(Code), [
    decode.at(["program"], dag_json.decoder(Nil)) |> decode.map(Program),
  ])
}

fn submission_fields(submission) {
  case submission {
    Code(code) -> [#("code", json.string(code))]
    Program(program) -> [#("program", dag_json.to_data_model(program))]
  }
}

pub fn submission_to_json(submission: Submission) -> json.Json {
  json.object(submission_fields(submission))
}

/// A submission sent after the last event of the terminal the caller has seen.
pub type SendCode {
  SendCode(cursor: Int, submission: Submission)
}

pub fn send_code_decoder() -> decode.Decoder(SendCode) {
  use cursor <- decode.field("cursor", decode.int)
  use submission <- decode.then(submission_decoder())
  decode.success(SendCode(cursor:, submission:))
}

pub fn send_code_to_json(send_code: SendCode) -> json.Json {
  let SendCode(cursor:, submission:) = send_code
  json.object([#("cursor", json.int(cursor)), ..submission_fields(submission)])
}

/// The sequence of the last event of a terminal.
pub type Cursor {
  Cursor(cursor: Int)
}

pub fn cursor_decoder() -> decode.Decoder(Cursor) {
  use cursor <- decode.field("cursor", decode.int)
  decode.success(Cursor(cursor:))
}

pub fn cursor_to_json(cursor: Cursor) -> json.Json {
  json.object([#("cursor", json.int(cursor.cursor))])
}

/// A submission and what it returned or why it failed, a turn without an outcome is running.
pub type Turn {
  Turn(submission: Submission, outcome: Option(Result(String, String)))
}

/// An event of a terminal, it is streamed with the event's sequence as its id and its kind as its name.
pub type TerminalEvent {
  /// A submission was sent to the terminal, it is running.
  Submitted(submission: Submission)
  /// The code running returned a value or failed.
  Concluded(outcome: Result(String, String))
  /// The variables of earlier code were cleared.
  Cleared
  /// Any other event, such as code making a request.
  Progressed
}

/// The name of the event on the stream.
pub fn terminal_event_name(event: TerminalEvent) -> String {
  case event {
    Submitted(..) -> "submitted"
    Concluded(..) -> "concluded"
    Cleared -> "cleared"
    Progressed -> "progressed"
  }
}

/// Decode the data of a streamed event with its name.
pub fn terminal_event_decoder(name: String) -> decode.Decoder(TerminalEvent) {
  case name {
    "submitted" -> submission_decoder() |> decode.map(Submitted)
    "concluded" -> outcome_decoder() |> decode.map(Concluded)
    "cleared" -> decode.success(Cleared)
    _ -> decode.success(Progressed)
  }
}

pub fn terminal_event_to_json(event: TerminalEvent) -> json.Json {
  case event {
    Submitted(submission) -> submission_to_json(submission)
    Concluded(outcome) -> json.object(outcome_fields(outcome))
    Cleared | Progressed -> json.object([])
  }
}

pub fn turn_decoder() -> decode.Decoder(Turn) {
  use submission <- decode.then(submission_decoder())
  use finished <- decode.optional_field("finished", True, decode.bool)
  case finished {
    False -> decode.success(Turn(submission:, outcome: None))
    True -> {
      use outcome <- decode.then(outcome_decoder())
      decode.success(Turn(submission:, outcome: Some(outcome)))
    }
  }
}

fn outcome_decoder() {
  decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
    decode.at(["error"], decode.string) |> decode.map(Error),
  ])
}

fn outcome_fields(outcome) {
  case outcome {
    Ok(value) -> [#("value", json.string(value))]
    Error(reason) -> [#("error", json.string(reason))]
  }
}

pub fn turn_to_json(turn: Turn) -> json.Json {
  json.object(turn_fields(turn))
}

fn turn_fields(turn) {
  let Turn(submission:, outcome:) = turn
  list.append(submission_fields(submission), case outcome {
    None -> [#("finished", json.bool(False))]
    Some(outcome) -> outcome_fields(outcome)
  })
}

/// A terminal runs code in a box, each turn is code sent to it.
/// Code is sent after the cursor, the sequence of the terminal's last event.
pub type Terminal {
  Terminal(id: String, box: String, cursor: Int, turns: List(Turn))
}

pub fn terminal_decoder() -> decode.Decoder(Terminal) {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  use cursor <- decode.field("cursor", decode.int)
  use turns <- decode.field("turns", decode.list(turn_decoder()))
  decode.success(Terminal(id:, box:, cursor:, turns:))
}

pub fn terminal_to_json(terminal: Terminal) -> json.Json {
  let Terminal(id:, box:, cursor:, turns:) = terminal
  json.object([
    #("id", json.string(id)),
    #("box", json.string(box)),
    #("cursor", json.int(cursor)),
    #("turns", json.array(turns, turn_to_json)),
  ])
}

/// The terminals attached to a box, the most recently attached first.
pub type Terminals {
  Terminals(ids: List(String))
}

pub fn terminals_decoder() -> decode.Decoder(Terminals) {
  use ids <- decode.field("ids", decode.list(decode.string))
  decode.success(Terminals(ids:))
}

pub fn terminals_to_json(terminals: Terminals) -> json.Json {
  let Terminals(ids:) = terminals
  json.object([#("ids", json.array(ids, json.string))])
}

/// The names of the llms a chat can be with.
pub type Llms {
  Llms(names: List(String))
}

pub fn llms_decoder() -> decode.Decoder(Llms) {
  use names <- decode.field("names", decode.list(decode.string))
  decode.success(Llms(names:))
}

pub fn llms_to_json(llms: Llms) -> json.Json {
  json.object([#("names", json.array(llms.names, json.string))])
}

/// Start a chat with the llm by sending it a message.
pub type StartChat {
  StartChat(llm: String, message: String)
}

pub fn start_chat_decoder() -> decode.Decoder(StartChat) {
  use llm <- decode.field("llm", decode.string)
  use message <- decode.field("message", decode.string)
  decode.success(StartChat(llm:, message:))
}

pub fn start_chat_to_json(start: StartChat) -> json.Json {
  let StartChat(llm:, message:) = start
  json.object([#("llm", json.string(llm)), #("message", json.string(message))])
}

/// The chats started in a box, the most recently started first.
pub type Chats {
  Chats(ids: List(String))
}

pub fn chats_decoder() -> decode.Decoder(Chats) {
  use ids <- decode.field("ids", decode.list(decode.string))
  decode.success(Chats(ids:))
}

pub fn chats_to_json(chats: Chats) -> json.Json {
  json.object([#("ids", json.array(chats.ids, json.string))])
}

/// A chat, its conversation and whether it is replying.
pub type Chat {
  Chat(
    id: String,
    box: String,
    llm: String,
    replying: Bool,
    messages: List(Message),
  )
}

pub fn chat_decoder() -> decode.Decoder(Chat) {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  use llm <- decode.field("llm", decode.string)
  use replying <- decode.field("replying", decode.bool)
  use messages <- decode.field("messages", decode.list(message_decoder()))
  decode.success(Chat(id:, box:, llm:, replying:, messages:))
}

pub fn chat_to_json(chat: Chat) -> json.Json {
  let Chat(id:, box:, llm:, replying:, messages:) = chat
  json.object([
    #("id", json.string(id)),
    #("box", json.string(box)),
    #("llm", json.string(llm)),
    #("replying", json.bool(replying)),
    #("messages", json.array(messages, message_to_json)),
  ])
}

/// A message of a conversation, in the shape OpenAI uses.
pub type Message {
  UserMessage(content: String)
  AssistantMessage(content: String, tool_calls: List(ToolCall))
  ToolMessage(tool_call_id: String, content: String)
}

pub fn message_decoder() -> decode.Decoder(Message) {
  use role <- decode.field("role", decode.string)
  use content <- decode.field("content", decode.string)
  case role {
    "assistant" -> {
      use tool_calls <- decode.field(
        "tool_calls",
        decode.list(tool_call_decoder()),
      )
      decode.success(AssistantMessage(content:, tool_calls:))
    }
    "tool" -> {
      use tool_call_id <- decode.field("tool_call_id", decode.string)
      decode.success(ToolMessage(tool_call_id:, content:))
    }
    _ -> decode.success(UserMessage(content:))
  }
}

pub fn message_to_json(message: Message) -> json.Json {
  case message {
    UserMessage(content:) ->
      json.object([
        #("role", json.string("user")),
        #("content", json.string(content)),
      ])
    AssistantMessage(content:, tool_calls:) ->
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string(content)),
        #("tool_calls", json.array(tool_calls, tool_call_to_json)),
      ])
    ToolMessage(tool_call_id:, content:) ->
      json.object([
        #("role", json.string("tool")),
        #("tool_call_id", json.string(tool_call_id)),
        #("content", json.string(content)),
      ])
  }
}

/// A call of a function, in the shape OpenAI uses, its arguments are a string of JSON.
pub type ToolCall {
  ToolCall(id: String, name: String, arguments: utils.Fields)
}

pub fn tool_call_decoder() -> decode.Decoder(ToolCall) {
  use id <- decode.field("id", decode.string)
  use name <- decode.subfield(["function", "name"], decode.string)
  use arguments <- decode.subfield(["function", "arguments"], decode.string)
  case json.parse(arguments, utils.fields_decoder()) {
    Ok(arguments) -> decode.success(ToolCall(id:, name:, arguments:))
    Error(_) ->
      decode.failure(ToolCall(id:, name:, arguments: dict.new()), "Arguments")
  }
}

pub fn tool_call_to_json(tool_call: ToolCall) -> json.Json {
  let ToolCall(id:, name:, arguments:) = tool_call
  json.object([
    #("id", json.string(id)),
    #("type", json.string("function")),
    #(
      "function",
      json.object([
        #("name", json.string(name)),
        #(
          "arguments",
          json.string(json.to_string(utils.fields_to_json(arguments))),
        ),
      ]),
    ),
  ])
}

/// A message for a chat.
pub type SendMessage {
  SendMessage(message: String)
}

pub fn send_message_decoder() -> decode.Decoder(SendMessage) {
  use message <- decode.field("message", decode.string)
  decode.success(SendMessage(message:))
}

pub fn send_message_to_json(send: SendMessage) -> json.Json {
  json.object([#("message", json.string(send.message))])
}

/// The reply of the llm, or why there is none.
pub type Reply {
  Reply(reply: Result(String, String))
}

pub fn reply_decoder() -> decode.Decoder(Reply) {
  decode.one_of(decode.at(["reply"], decode.string) |> decode.map(Ok), [
    decode.at(["error"], decode.string) |> decode.map(Error),
  ])
  |> decode.map(Reply)
}

pub fn reply_to_json(reply: Reply) -> json.Json {
  case reply.reply {
    Ok(reply) -> json.object([#("reply", json.string(reply))])
    Error(reason) -> json.object([#("error", json.string(reason))])
  }
}

/// The thinking and text of the completion the llm is writing.
pub type Arriving {
  Arriving(thinking: String, text: String)
}

pub fn arriving_decoder() -> decode.Decoder(Arriving) {
  use thinking <- decode.field("thinking", decode.string)
  use text <- decode.field("text", decode.string)
  decode.success(Arriving(thinking:, text:))
}

pub fn arriving_to_json(arriving: Arriving) -> json.Json {
  let Arriving(thinking:, text:) = arriving
  json.object([
    #("thinking", json.string(thinking)),
    #("text", json.string(text)),
  ])
}
