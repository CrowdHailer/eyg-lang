//// The API of the service, every request after signing in has the member's token.
//// Each function makes an effect that sends the response to the app as a message.

import cloud_client/draft
import eyg/ir/dag_json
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

pub type Box {
  Box(id: String, name: Option(String), sequence: Int, root: String)
}

pub type Terminal {
  Terminal(id: String, box: String)
}

/// A terminal or chat as it is listed.
pub type Listed {
  Listed(kind: Kind, id: String, box: String, box_name: Option(String), at: Int)
}

pub type Kind {
  /// What made the terminal, a person, a schedule or a tool call.
  TerminalBy(String)
  ChatWith(String)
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

pub type Chat {
  Chat(
    id: String,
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

/// The member signed in.
pub type Me {
  Me(email: String, organisation: String)
}

pub type Failure {
  /// The token is not valid, the member must sign in again.
  SignedOut
  Failed(String)
}

pub type Reply(a) =
  Result(a, Failure)

@external(javascript, "../cloud_client_ffi.mjs", "origin")
fn origin() -> String

// Send a request, the response body is decoded as JSON, or is the text when `decoder` is `None`.
fn request(
  token: String,
  method: http.Method,
  path: String,
  body: Option(#(String, String)),
  read: fn(String) -> Result(a, Nil),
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
    fetch.read_text_body(response)
  }
  |> promise.map(fn(response) {
    case response {
      Error(_) -> Error(Failed("The service could not be reached"))
      Ok(response) if response.status == 401 -> Error(SignedOut)
      Ok(response) if response.status >= 400 ->
        Error(Failed(
          json.parse(response.body, decode.at(["reason"], decode.string))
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

fn get(token, path, decoder, then) {
  reply(fn() { request(token, http.Get, path, None, decoded(decoder)) }, then)
}

fn post(token, path, body, decoder, then) {
  reply(
    fn() {
      let body = #("application/json", json.to_string(body))
      request(token, http.Post, path, Some(body), decoded(decoder))
    },
    then,
  )
}

/// Sign in, or sign up when there is an organisation name, the reply is the token.
pub fn sign_in(
  email: String,
  password: String,
  organisation: Option(String),
  then: fn(Reply(String)) -> msg,
) -> Effect(msg) {
  let fields = [
    #("email", json.string(email)),
    #("password", json.string(password)),
  ]
  let token = decode.at(["token"], decode.string)
  case organisation {
    Some(name) ->
      post(
        "",
        "/access/sign_up",
        json.object([#("organisation", json.string(name)), ..fields]),
        token,
        then,
      )
    None -> post("", "/access/sign_in", json.object(fields), token, then)
  }
}

pub fn sign_out(token, then: fn(Reply(Nil)) -> msg) {
  post(token, "/access/sign_out", json.object([]), decode.success(Nil), then)
}

pub fn me(token, then: fn(Reply(Me)) -> msg) {
  get(
    token,
    "/access/me",
    {
      use email <- decode.field("email", decode.string)
      use organisation <- decode.subfield(
        ["organisation", "name"],
        decode.string,
      )
      decode.success(Me(email:, organisation:))
    },
    then,
  )
}

fn box_decoder() {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.optional(decode.string))
  use sequence <- decode.field("sequence", decode.int)
  use root <- decode.field("root", decode.string)
  decode.success(Box(id:, name:, sequence:, root:))
}

pub fn boxes(token, then: fn(Reply(List(Box))) -> msg) {
  get(token, "/boxes", decode.list(box_decoder()), then)
}

pub fn box(token, id, then: fn(Reply(Box)) -> msg) {
  get(token, "/boxes/" <> id, box_decoder(), then)
}

/// A new named box, or a copy of the box `from` if there is one.
pub fn create_box(
  token,
  name: String,
  from: Option(String),
  then: fn(Reply(Box)) -> msg,
) {
  let from = case from {
    Some(id) -> [#("from", json.string(id))]
    None -> []
  }
  post(
    token,
    "/boxes",
    json.object([#("name", json.string(name)), ..from]),
    box_decoder(),
    then,
  )
}

/// The latest entries of a directory of the box, and the root of the files they are in.
pub fn directory(
  token,
  box,
  path,
  then: fn(Reply(#(String, List(Entry)))) -> msg,
) {
  get(
    token,
    "/boxes/" <> box <> "/files" <> path,
    {
      use root <- decode.field("root", decode.string)
      use entries <- decode.field(
        "entries",
        decode.list({
          use name <- decode.field("name", decode.string)
          use kind <- decode.field("type", decode.string)
          use size <- decode.optional_field("size", 0, decode.int)
          decode.success(Entry(name:, directory: kind == "directory", size:))
        }),
      )
      decode.success(#(root, entries))
    },
    then,
  )
}

/// The contents of a file of the box as text.
pub fn file(token, box, path, then: fn(Reply(String)) -> msg) {
  reply(
    fn() {
      request(token, http.Get, "/boxes/" <> box <> "/files" <> path, None, Ok)
    },
    then,
  )
}

fn terminal_decoder() {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  decode.success(Terminal(id:, box:))
}

/// A terminal in the box, or in a new unnamed box.
pub fn start_terminal(
  token,
  box: Option(String),
  then: fn(Reply(Terminal)) -> msg,
) {
  let path = case box {
    Some(box) -> "/boxes/" <> box <> "/terminals"
    None -> "/terminals"
  }
  post(token, path, json.object([]), terminal_decoder(), then)
}

/// The terminals and chats of the box, or the most recent of the organisation, newest first.
pub fn listed(token, box: Option(Box), then: fn(Reply(List(Listed))) -> msg) {
  let #(terminals, chats, box_name) = case box {
    Some(box) -> #(
      "/boxes/" <> box.id <> "/terminals",
      "/boxes/" <> box.id <> "/chats",
      box.name,
    )
    None -> #("/terminals?unnamed=true", "/chats?unnamed=true", None)
  }
  let get_list = fn(path, decoder) {
    request(token, http.Get, path, None, decoded(decode.list(decoder)))
    |> promise.map(
      result.map(
        _,
        list.map(_, fn(listed: Listed) {
          case listed.box_name {
            None -> Listed(..listed, box_name:)
            Some(_) -> listed
          }
        }),
      ),
    )
  }
  reply(
    fn() {
      use terminals <- promise.await(get_list(terminals, listed_decoder(True)))
      use chats <- promise.map(get_list(chats, listed_decoder(False)))
      use terminals <- result.try(terminals)
      use chats <- result.map(chats)
      list.append(terminals, chats)
      |> list.sort(fn(a: Listed, b: Listed) { int.compare(b.at, a.at) })
    },
    then,
  )
}

fn listed_decoder(terminal: Bool) {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  use box_name <- decode.optional_field(
    "box_name",
    None,
    decode.optional(decode.string),
  )
  use at <- decode.optional_field("at", 0, decode.int)
  use kind <- decode.then(case terminal {
    True ->
      decode.optional_field("by", "person", decode.string, decode.success)
      |> decode.map(TerminalBy)
    False ->
      decode.field("llm", decode.string, decode.success) |> decode.map(ChatWith)
  })
  decode.success(Listed(kind:, id:, box:, box_name:, at:))
}

/// The terminal's submissions, oldest first.
pub fn turns(token, terminal, then: fn(Reply(List(Turn))) -> msg) {
  get(
    token,
    "/terminals/" <> terminal,
    decode.at(["turns"], decode.list(turn_decoder())),
    then,
  )
}

fn turn_decoder() {
  use input <- decode.then(
    decode.one_of(decode.at(["code"], decode.string) |> decode.map(draft.Code), [
      decode.at(["program"], dag_json.decoder(Nil)) |> decode.map(draft.Program),
    ]),
  )
  use finished <- decode.optional_field("finished", True, decode.bool)
  case finished {
    False -> decode.success(Turn(input, None))
    True -> {
      use output <- decode.optional_field(
        "output",
        [],
        decode.list(decode.string),
      )
      use outcome <- decode.then(
        decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
          decode.at(["error"], decode.string) |> decode.map(Error),
        ]),
      )
      decode.success(Turn(input, Some(Ended(output:, outcome:))))
    }
  }
}

/// Run the input in the terminal, the reply is what it came to.
pub fn submit(
  token,
  terminal,
  input: draft.Input,
  then: fn(Reply(Turn)) -> msg,
) {
  let body = case input {
    draft.Code(code) -> json.object([#("code", json.string(code))])
    draft.Program(program) ->
      json.object([#("program", dag_json.to_data_model(program))])
  }
  post(
    token,
    "/terminals/" <> terminal <> "/submissions",
    body,
    turn_decoder(),
    then,
  )
}

pub fn halt(token, terminal, then: fn(Reply(Nil)) -> msg) {
  post(
    token,
    "/terminals/" <> terminal <> "/halt",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

pub fn clear(token, terminal, then: fn(Reply(Nil)) -> msg) {
  post(
    token,
    "/terminals/" <> terminal <> "/clear",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

pub fn llms(token, then: fn(Reply(List(String))) -> msg) {
  get(token, "/llms", decode.list(decode.string), then)
}

pub fn start_chat(token, box, llm, then: fn(Reply(String)) -> msg) {
  post(
    token,
    "/boxes/" <> box <> "/chats",
    json.object([#("llm", json.string(llm))]),
    decode.at(["id"], decode.string),
    then,
  )
}

pub fn chat(token, id, then: fn(Reply(Chat)) -> msg) {
  get(
    token,
    "/chats/" <> id,
    {
      use id <- decode.field("id", decode.string)
      use box <- decode.field("box", decode.string)
      use llm <- decode.field("llm", decode.string)
      use replying <- decode.field("replying", decode.bool)
      use messages <- decode.field("messages", decode.list(message_decoder()))
      decode.success(Chat(id:, box:, llm:, replying:, messages:))
    },
    then,
  )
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
        decode.list(decode.at(["name"], decode.string)),
      )
      decode.success(Assistant(content, calls))
    }
    _ -> decode.success(Tool(content))
  }
}

/// Send a message, `wait` is whether the reply waits for the llm's reply.
pub fn send_message(token, chat, message, wait, then: fn(Reply(Nil)) -> msg) {
  post(
    token,
    "/chats/" <> chat <> "/messages",
    json.object([#("message", json.string(message)), #("wait", json.bool(wait))]),
    decode.success(Nil),
    then,
  )
}

pub fn cancel_chat(token, chat, then: fn(Reply(Nil)) -> msg) {
  post(
    token,
    "/chats/" <> chat <> "/cancel",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

/// The completion the chat's llm is writing, as much as has arrived.
pub fn arriving(token, chat, then: fn(Reply(#(String, String))) -> msg) {
  get(
    token,
    "/chats/" <> chat <> "/arriving",
    {
      use thinking <- decode.field("thinking", decode.string)
      use text <- decode.field("text", decode.string)
      decode.success(#(thinking, text))
    },
    then,
  )
}

pub fn secrets(token, then: fn(Reply(List(String))) -> msg) {
  get(token, "/secrets", decode.list(decode.string), then)
}

pub fn set_secret(token, name, value: String, then: fn(Reply(Nil)) -> msg) {
  reply(
    fn() {
      let body = #("text/plain", value)
      request(token, http.Put, "/secrets/" <> name, Some(body), fn(_) {
        Ok(Nil)
      })
    },
    then,
  )
}

pub fn delete_secret(token, name, then: fn(Reply(Nil)) -> msg) {
  reply(
    fn() {
      request(token, http.Delete, "/secrets/" <> name, None, fn(_) { Ok(Nil) })
    },
    then,
  )
}
