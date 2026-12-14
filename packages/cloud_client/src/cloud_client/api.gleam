//// The API of the service, every request after signing in has the member's token.
//// Each function makes an effect that sends the response to the app as a message.

import gleam/bit_array
import gleam/dict
import gleam/dynamic/decode
import gleam/fetch
import gleam/http
import gleam/http/request
import gleam/javascript/promise.{type Promise}
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import lustre/effect.{type Effect}
import oas/generator/utils
import overlay/llm/chat as llm_chat
import overlay/llm/tool
import unixfs

pub type Box {
  Box(id: String, name: Option(String), sequence: Int, root: String)
}

/// A terminal in a box, it has no id until its first code is run.
pub type Terminal {
  Terminal(id: Option(String), box: String)
}

/// A terminal or chat as it is listed.
pub type Listed {
  ListedTerminal(id: String)
  ListedChat(id: String)
}

/// Code sent to a terminal, and what it came to once it has finished.
pub type Turn {
  Turn(code: String, outcome: Option(Result(String, String)))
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
    // The organisation's provider, the model and the name of the box's policy the llm's code runs with,
    // they are empty for a chat that was opened.
    provider: String,
    model: String,
    policy: String,
    read: Conversation,
  )
}

/// A chat as it is read, see `GET /chats/:id` of the cloud.
pub type Conversation {
  Conversation(
    replying: Bool,
    // The text of the reply streamed so far.
    streaming: Option(String),
    // Why the last reply failed.
    failure: Option(String),
    steering: List(String),
    follow_ups: List(String),
    // Why the reply was stopped.
    notice: Option(String),
    // The newest first, as overlay keeps them.
    messages: llm_chat.History,
  )
}

/// A chat that has not been sent a message.
pub fn unsent() {
  Conversation(False, None, None, [], [], None, [])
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
      Entry(
        name: unixfs.segment_to_string(link.name),
        directory:,
        size: link.size,
      )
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

/// Attach a terminal to the box and send its first code, the reply is the terminal's id.
/// What the code returns is read with the terminal, see `transcript`.
pub fn start_terminal(
  session: Session,
  box: String,
  code: String,
  then: fn(Reply(String)) -> msg,
) {
  reply(
    fn() {
      use id <- promise.try_await(request(
        session.token,
        http.Post,
        "/boxes/" <> box <> "/terminals",
        None,
        decoded(decode.at(["id"], decode.string)),
      ))
      send_code(session, id, code)
      |> promise.map(result.replace(_, id))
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

/// The terminal's turns, oldest first.
pub fn transcript(
  session: Session,
  terminal,
  then: fn(Reply(List(Turn))) -> msg,
) {
  get(
    session,
    "/terminals/" <> terminal <> "/turns",
    decode.at(["turns"], decode.list(turn_decoder())),
    then,
  )
}

fn turn_decoder() {
  use code <- decode.field("code", decode.string)
  use outcome <- decode.then(
    decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
      decode.at(["error"], decode.string) |> decode.map(Error),
    ])
    |> decode.optional,
  )
  decode.success(Turn(code:, outcome:))
}

/// Send code to the terminal, the reply is once it is checked and running.
/// What the code returns is read with the terminal, see `transcript`.
pub fn submit(session: Session, terminal, code, then: fn(Reply(Nil)) -> msg) {
  reply(fn() { send_code(session, terminal, code) }, then)
}

// The cursor is not checked by the service.
fn send_code(session: Session, terminal, code) {
  let body =
    json.object([#("cursor", json.int(0)), #("code", json.string(code))])
  request(
    session.token,
    http.Post,
    "/terminals/" <> terminal <> "/submissions",
    Some(#("application/json", json.to_string(body))),
    decoded(decode.success(Nil)),
  )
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

/// The names of the organisation's llm providers, a chat is with one of them.
pub fn providers(session: Session, then: fn(Reply(List(String))) -> msg) {
  let name = decode.field("name", decode.string, decode.success)
  get(session, "/providers", decode.at(["providers"], decode.list(name)), then)
}

/// Start a chat in the box with the model of the provider named `provider`, the reply is the chat's id.
/// The llm's code runs with the box's policy named `policy`.
pub fn start_chat(
  session: Session,
  box,
  provider,
  model,
  policy,
  then: fn(Reply(String)) -> msg,
) {
  post(
    session,
    "/boxes/" <> box <> "/chats",
    json.object([
      #("provider", json.string(provider)),
      #("model", json.string(model)),
      #("policy", json.string(policy)),
    ]),
    decode.at(["id"], decode.string),
    then,
  )
}

/// Whether the chat is replying, the text of the reply streamed so far, and its messages.
pub fn chat(session: Session, id, then: fn(Reply(Conversation)) -> msg) {
  let strings = decode.list(decode.string)
  let path = "/chats/" <> id
  reply(
    fn() {
      use status <- promise.try_await(request(
        session.token,
        http.Get,
        path,
        None,
        decoded({
          use replying <- decode.field("replying", decode.bool)
          use streaming <- decode.field(
            "streaming",
            decode.optional(decode.string),
          )
          use failure <- decode.field("failure", decode.optional(decode.string))
          use steering <- decode.field("steering", strings)
          use follow_ups <- decode.field("follow_ups", strings)
          use notice <- decode.field("notice", decode.optional(decode.string))
          decode.success(fn(messages) {
            Conversation(
              replying:,
              streaming:,
              failure:,
              steering:,
              follow_ups:,
              notice:,
              messages:,
            )
          })
        }),
      ))
      use messages <- promise.map_try(request(
        session.token,
        http.Get,
        path <> "/messages",
        None,
        decoded(decode.at(["messages"], decode.list(message_decoder()))),
      ))
      Ok(status(list.reverse(messages)))
    },
    then,
  )
}

// Messages are in the shape OpenAI uses, the arguments of a call are encoded as JSON.
fn message_decoder() {
  use role <- decode.field("role", decode.string)
  use content <- decode.field("content", decode.string)
  case role {
    "user" -> decode.success(llm_chat.UserMessage(content, []))
    "assistant" -> {
      use calls <- decode.optional_field(
        "tool_calls",
        [],
        decode.list(call_decoder()),
      )
      decode.success(llm_chat.AssistantMessage("", content, calls))
    }
    _ -> {
      use id <- decode.optional_field("tool_call_id", "", decode.string)
      decode.success(llm_chat.ToolResultMessage(id, content, []))
    }
  }
}

fn call_decoder() {
  use id <- decode.field("id", decode.string)
  use name <- decode.subfield(["function", "name"], decode.string)
  use arguments <- decode.subfield(["function", "arguments"], decode.string)
  let arguments =
    json.parse(arguments, utils.fields_decoder())
    |> result.unwrap(dict.new())
  decode.success(tool.Call(id, tool.FunctionCall(name, arguments)))
}

/// Send a message, the reply is as soon as it is recorded. Read the chat for the llm's reply.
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

/// Send a message once the chat would otherwise stop, at once if it is not replying.
pub fn follow_up(session: Session, chat, message, then: fn(Reply(Nil)) -> msg) {
  post(
    session,
    "/chats/" <> chat <> "/follow_ups",
    json.object([#("message", json.string(message))]),
    decode.success(Nil),
    then,
  )
}

/// Ask again for the reply that failed, read the chat for it.
pub fn retry_chat(session: Session, chat, then: fn(Reply(Nil)) -> msg) {
  post(
    session,
    "/chats/" <> chat <> "/retry",
    json.object([]),
    decode.success(Nil),
    then,
  )
}

/// Stop the chat replying, the code of its tool call is halted.
pub fn stop_chat(session: Session, chat, then: fn(Reply(Nil)) -> msg) {
  post(
    session,
    "/chats/" <> chat <> "/stop",
    json.object([]),
    decode.success(Nil),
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
