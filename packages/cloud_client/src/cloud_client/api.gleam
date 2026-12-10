//// The API of the service, every request after signing in has the member's token.
//// Each function makes an effect that sends the response to the app as a message.

import cloud_client/draft
import eyg/ir/dag_json
import gleam/bit_array
import gleam/dynamic/decode
import gleam/fetch
import gleam/http
import gleam/http/request
import gleam/int
import gleam/javascript/promise.{type Promise}
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import lustre/effect.{type Effect}
import unixfs

pub type Box {
  Box(id: String, name: Option(String), sequence: Int, root: String)
}

/// A terminal in a box, it has no id until its first code is run.
/// Code is sent after the cursor, the sequence of the last event of the terminal that was read.
pub type Terminal {
  Terminal(id: Option(String), box: String, cursor: Int)
}

/// The submissions to a terminal, oldest first, and the cursor to send code after.
pub type Transcript {
  Transcript(cursor: Int, turns: List(Turn))
}

/// An event of a terminal, as it changes what the terminal shows.
pub type Update {
  /// Code was sent to the terminal, it is running.
  Submitted(input: draft.Input)
  /// The code running returned a value or failed.
  Concluded(outcome: Result(String, String))
  /// Any other event, such as code making a request.
  Progressed
}

/// A terminal or chat as it is listed.
pub type Listed {
  ListedTerminal(id: String)
  ListedChat(id: String)
}

/// A submission to a terminal, and what it came to if it has finished.
pub type Turn {
  Turn(input: draft.Input, ended: Option(Ended))
}

pub type Ended {
  Ended(output: List(String), outcome: Result(String, String))
}

/// An entry of a directory.
pub type Entry {
  Entry(name: String, directory: Bool, size: Int)
}

/// A chat with an llm about a box, it has no id until its first message is sent.
pub type Chat {
  Chat(
    id: Option(String),
    box: String,
    llm: String,
    replying: Bool,
    messages: List(Message),
  )
}

pub type Message {
  User(String)
  Assistant(text: String, calls: List(String))
  Tool(text: String)
}

/// The member signed in, the token of their session is empty when no one is.
/// Requests are to the organisation of the member.
pub type Session {
  Session(token: String, email: String)
}

pub const signed_out = Session(token: "", email: "")

pub type Failure {
  /// The token is not valid, the member must sign in again.
  SignedOut
  Failed(String)
}

pub type Reply(a) =
  Result(a, Failure)

@external(javascript, "../cloud_client_ffi.mjs", "origin")
fn origin() -> String

@external(javascript, "../cloud_client_ffi.mjs", "follow")
fn follow_stream(
  url: String,
  token: String,
  received: fn(String, String, String) -> Nil,
  ended: fn() -> Nil,
) -> Nil

// Send a request, the response body is read as text.
fn request(
  token: String,
  method: http.Method,
  path: String,
  body: Option(#(String, String)),
  read: fn(String) -> Result(a, Nil),
) -> Promise(Reply(a)) {
  use bits <- send(token, method, path, body)
  bit_array.to_string(bits) |> result.try(read)
}

// Send a request, the response body is read by `read`.
fn send(
  token: String,
  method: http.Method,
  path: String,
  body: Option(#(String, String)),
  read: fn(BitArray) -> Result(a, Nil),
) -> Promise(Reply(a)) {
  let assert Ok(request) = request.to(origin() <> path)
  let request =
    request
    |> request.set_method(method)
    |> request.set_header("authorization", "Bearer " <> token)
  let request = case body {
    Some(#(content_type, body)) ->
      request
      |> request.set_header("content-type", content_type)
      |> request.set_body(body)
    None -> request
  }
  {
    use response <- promise.try_await(fetch.send(request))
    fetch.read_bytes_body(response)
  }
  |> promise.map(fn(response) {
    case response {
      Error(_) -> Error(Failed("The service could not be reached"))
      Ok(response) if response.status == 401 -> Error(SignedOut)
      Ok(response) if response.status >= 400 ->
        Error(Failed(
          json.parse_bits(response.body, decode.at(["reason"], decode.string))
          |> result.unwrap("The request failed"),
        ))
      Ok(response) ->
        read(response.body)
        |> result.replace_error(Failed("The response was not understood"))
    }
  })
}

fn decoded(decoder) {
  fn(body) {
    case body {
      "" -> json.parse("null", decoder)
      body -> json.parse(body, decoder)
    }
    |> result.replace_error(Nil)
  }
}

// The request is sent when the effect runs, the reply is given to the app as a message.
fn reply(
  send: fn() -> Promise(Reply(a)),
  then: fn(Reply(a)) -> msg,
) -> Effect(msg) {
  use dispatch <- effect.from
  promise.map(send(), fn(reply) { dispatch(then(reply)) })
  Nil
}

fn get(session: Session, path, decoder, then) {
  reply(
    fn() { request(session.token, http.Get, path, None, decoded(decoder)) },
    then,
  )
}

fn post(session: Session, path, body, decoder, then) {
  reply(
    fn() {
      let body = #("application/json", json.to_string(body))
      request(session.token, http.Post, path, Some(body), decoded(decoder))
    },
    then,
  )
}

/// Sign in, or sign up.
pub fn sign_in(
  email: String,
  password: String,
  signing_up: Bool,
  then: fn(Reply(Session)) -> msg,
) -> Effect(msg) {
  let path = case signing_up {
    True -> "/sign_up"
    False -> "/sign_in"
  }
  let body =
    json.object([
      #("email", json.string(email)),
      #("password", json.string(password)),
    ])
    |> json.to_string
  let decoder = {
    use token <- decode.field("token", decode.string)
    decode.success(Session(token:, email:))
  }
  reply(
    fn() {
      request(
        "",
        http.Post,
        path,
        Some(#("application/json", body)),
        decoded(decoder),
      )
    },
    then,
  )
}

pub fn sign_out(session: Session, then: fn(Reply(Nil)) -> msg) {
  reply(
    fn() {
      request(session.token, http.Post, "/sign_out", None, fn(_) { Ok(Nil) })
    },
    then,
  )
}

// A named box as it is listed, one with no files has no sequence or root.
fn named_decoder() {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use sequence <- decode.field("seq", decode.optional(decode.int))
  use root <- decode.field("root", decode.optional(decode.string))
  let sequence = option.unwrap(sequence, 0)
  decode.success(Box(
    id:,
    name: Some(name),
    sequence:,
    root: option.unwrap(root, ""),
  ))
}

/// The named boxes.
pub fn boxes(session: Session, then: fn(Reply(List(Box))) -> msg) {
  let decoder = decode.at(["boxes"], decode.list(named_decoder()))
  get(session, "/boxes", decoder, then)
}

/// A new named box.
pub fn create_box(session: Session, name: String, then: fn(Reply(Box)) -> msg) {
  post(session, "/boxes", name_json(name), named_decoder(), then)
}

fn name_json(name) {
  json.object([#("name", json.string(name))])
}

// The root of the latest files of the box, a box without files has none.
fn latest_root(token, box) -> Promise(Reply(Option(String))) {
  let root = decode.field("root", decode.string, decode.success)
  let decoder = decode.at(["revisions"], decode.list(root))
  use roots <- request(token, http.Get, "/boxes/" <> box <> "/revisions", None)
  decoded(decoder)(roots)
  |> result.map(fn(roots) { option.from_result(list.first(roots)) })
}

// The entry at the path of the latest files of the box, a file's contents or a directory's block.
fn entry(token, box, path, read: fn(BitArray) -> Result(a, Nil)) {
  use root <- promise.try_await(latest_root(token, box))
  case root {
    Some(root) ->
      send(token, http.Get, "/roots/" <> root <> "/entries" <> path, None, read)
      |> promise.map(result.map(_, fn(entry) { #(root, Some(entry)) }))
    None -> promise.resolve(Ok(#("", None)))
  }
}

/// The latest entries of a directory of the box, and the root of the files they are in.
pub fn directory(
  session: Session,
  box,
  path,
  then: fn(Reply(#(String, List(Entry)))) -> msg,
) {
  let read = fn(block) {
    use links <- result.map(unixfs.decode_directory(block))
    list.map(links, fn(link: unixfs.Link) {
      let directory = link.cid.content_type == unixfs.dag_pb_code
      Entry(name: link.name, directory:, size: link.size)
    })
  }
  reply(
    fn() {
      entry(session.token, box, path, read)
      |> promise.map(
        result.map(_, fn(found) { #(found.0, option.unwrap(found.1, [])) }),
      )
    },
    then,
  )
}

/// The contents of a file of the box as text.
pub fn file(session: Session, box, path, then: fn(Reply(String)) -> msg) {
  reply(
    fn() {
      entry(session.token, box, path, bit_array.to_string)
      |> promise.map(fn(found) {
        case found {
          Ok(#(_, Some(text))) -> Ok(text)
          Ok(#(_, None)) -> Error(Failed("The box has no files"))
          Error(reason) -> Error(reason)
        }
      })
    },
    then,
  )
}

/// Attach a terminal to the box and send its first code, the reply is the terminal's id and the cursor it was attached at.
/// Follow the terminal after the cursor for the code and what it returns.
pub fn start_terminal(
  session: Session,
  box: String,
  input: draft.Input,
  then: fn(Reply(#(String, Int))) -> msg,
) {
  reply(
    fn() {
      use #(id, cursor) <- promise.try_await(request(
        session.token,
        http.Post,
        "/boxes/" <> box <> "/terminals",
        None,
        decoded({
          use id <- decode.field("id", decode.string)
          use cursor <- decode.field("cursor", decode.int)
          decode.success(#(id, cursor))
        }),
      ))
      let body = #(
        "application/json",
        json.to_string(submission_json(cursor, input)),
      )
      request(
        session.token,
        http.Post,
        "/terminals/" <> id <> "/submissions",
        Some(body),
        decoded(decode.at(["cursor"], decode.int)),
      )
      |> promise.map(result.replace(_, #(id, cursor)))
    },
    then,
  )
}

/// The terminals and chats of the box.
pub fn listed(
  session: Session,
  box: Box,
  then: fn(Reply(List(Listed))) -> msg,
) {
  let ids = fn(path, listed) {
    request(
      session.token,
      http.Get,
      path,
      None,
      decoded(decode.at(["ids"], decode.list(decode.map(decode.string, listed)))),
    )
  }
  reply(
    fn() {
      use terminals <- promise.await(ids(
        "/boxes/" <> box.id <> "/terminals",
        ListedTerminal,
      ))
      use chats <- promise.map(ids("/boxes/" <> box.id <> "/chats", ListedChat))
      use terminals <- result.try(terminals)
      use chats <- result.map(chats)
      list.append(terminals, chats)
    },
    then,
  )
}

/// The terminal's submissions, oldest first.
pub fn transcript(
  session: Session,
  terminal,
  then: fn(Reply(Transcript)) -> msg,
) {
  get(
    session,
    "/terminals/" <> terminal,
    {
      use cursor <- decode.field("cursor", decode.int)
      use turns <- decode.field("turns", decode.list(turn_decoder()))
      decode.success(Transcript(cursor:, turns:))
    },
    then,
  )
}

fn turn_decoder() {
  use input <- decode.then(input_decoder())
  use finished <- decode.optional_field("finished", True, decode.bool)
  case finished {
    False -> decode.success(Turn(input, None))
    True -> {
      use output <- decode.optional_field(
        "output",
        [],
        decode.list(decode.string),
      )
      use outcome <- decode.then(outcome_decoder())
      decode.success(Turn(input, Some(Ended(output:, outcome:))))
    }
  }
}

fn input_decoder() {
  decode.one_of(decode.at(["code"], decode.string) |> decode.map(draft.Code), [
    decode.at(["program"], dag_json.decoder(Nil)) |> decode.map(draft.Program),
  ])
}

fn outcome_decoder() {
  decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
    decode.at(["error"], decode.string) |> decode.map(Error),
  ])
}

/// Send the input to the terminal after the cursor, the reply is the sequence of its event once it is recorded.
/// Follow the terminal for what it returns.
pub fn submit(
  session: Session,
  terminal,
  cursor,
  input: draft.Input,
  then: fn(Reply(Int)) -> msg,
) {
  post(
    session,
    "/terminals/" <> terminal <> "/submissions",
    submission_json(cursor, input),
    decode.at(["cursor"], decode.int),
    then,
  )
}

/// Follow the events of the terminal after the cursor, each is given with its sequence as it is recorded.
/// One terminal is followed at a time, following another stops following the first.
/// `ended` is sent if the stream ends while the terminal is followed.
pub fn follow(
  session: Session,
  terminal: String,
  after: Int,
  updated: fn(Int, Update) -> msg,
  ended: msg,
) -> Effect(msg) {
  use dispatch <- effect.from
  let url =
    origin()
    <> "/terminals/"
    <> terminal
    <> "/events?after="
    <> int.to_string(after)
  follow_stream(
    url,
    session.token,
    fn(id, name, data) {
      case int.parse(id), json.parse(data, update_decoder(name)) {
        Ok(sequence), Ok(update) -> dispatch(updated(sequence, update))
        _, _ -> Nil
      }
    },
    fn() { dispatch(ended) },
  )
}

fn update_decoder(name) {
  case name {
    "submitted" -> input_decoder() |> decode.map(Submitted)
    "concluded" -> outcome_decoder() |> decode.map(Concluded)
    _ -> decode.success(Progressed)
  }
}

fn submission_json(cursor, input) {
  json.object([
    #("cursor", json.int(cursor)),
    case input {
      draft.Code(code) -> #("code", json.string(code))
      draft.Program(program) -> #("program", dag_json.to_data_model(program))
    },
  ])
}

/// Stop the code running in the terminal.
pub fn halt(session: Session, terminal, then: fn(Reply(Nil)) -> msg) {
  post(
    session,
    "/terminals/" <> terminal <> "/halt",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

pub fn llms(session: Session, then: fn(Reply(List(String))) -> msg) {
  get(session, "/llms", decode.at(["names"], decode.list(decode.string)), then)
}

/// Start a chat in the box by sending its first message, the reply is the chat once the llm has replied.
pub fn start_chat(
  session: Session,
  box,
  llm,
  message,
  then: fn(Reply(Chat)) -> msg,
) {
  post(
    session,
    "/boxes/" <> box <> "/chats",
    json.object([
      #("llm", json.string(llm)),
      #("message", json.string(message)),
    ]),
    chat_decoder(),
    then,
  )
}

pub fn chat(session: Session, id, then: fn(Reply(Chat)) -> msg) {
  get(session, "/chats/" <> id, chat_decoder(), then)
}

fn chat_decoder() {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  use llm <- decode.field("llm", decode.string)
  use replying <- decode.field("replying", decode.bool)
  use messages <- decode.field("messages", decode.list(message_decoder()))
  decode.success(Chat(id: Some(id), box:, llm:, replying:, messages:))
}

fn message_decoder() {
  use role <- decode.field("role", decode.string)
  use content <- decode.field("content", decode.string)
  case role {
    "user" -> decode.success(User(content))
    "assistant" -> {
      use calls <- decode.optional_field(
        "tool_calls",
        [],
        decode.list(decode.at(["function", "name"], decode.string)),
      )
      decode.success(Assistant(content, calls))
    }
    _ -> decode.success(Tool(content))
  }
}

/// Send a message, the reply comes after the llm's reply,
/// or at once when the chat was replying and the message is added to that reply.
pub fn send_message(
  session: Session,
  chat,
  message,
  then: fn(Reply(Nil)) -> msg,
) {
  post(
    session,
    "/chats/" <> chat <> "/messages",
    json.object([#("message", json.string(message))]),
    decode.success(Nil),
    then,
  )
}

pub fn cancel_chat(session: Session, chat, then: fn(Reply(Nil)) -> msg) {
  post(
    session,
    "/chats/" <> chat <> "/cancel",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

/// The completion the chat's llm is writing, as much as has arrived.
pub fn arriving(
  session: Session,
  chat,
  then: fn(Reply(#(String, String))) -> msg,
) {
  get(
    session,
    "/chats/" <> chat <> "/arriving",
    {
      use thinking <- decode.field("thinking", decode.string)
      use text <- decode.field("text", decode.string)
      decode.success(#(thinking, text))
    },
    then,
  )
}

pub fn secrets(session: Session, then: fn(Reply(List(String))) -> msg) {
  get(
    session,
    "/secrets",
    decode.at(["names"], decode.list(decode.string)),
    then,
  )
}

pub fn set_secret(
  session: Session,
  name,
  value: String,
  then: fn(Reply(Nil)) -> msg,
) {
  reply(
    fn() {
      let body = #("text/plain", value)
      request(session.token, http.Put, "/secrets/" <> name, Some(body), fn(_) {
        Ok(Nil)
      })
    },
    then,
  )
}

pub fn delete_secret(session: Session, name, then: fn(Reply(Nil)) -> msg) {
  reply(
    fn() {
      request(session.token, http.Delete, "/secrets/" <> name, None, fn(_) {
        Ok(Nil)
      })
    },
    then,
  )
}
