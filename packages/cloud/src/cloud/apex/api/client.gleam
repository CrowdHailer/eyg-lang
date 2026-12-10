import cloud/apex/api/schema
import gleam/http
import gleam/http/response
import gleam/int
import gleam/json
import gleam/option
import gleam/result
import gleam/string
import ogre/operation

pub fn sign_in_operation(email, password) {
  let credentials = schema.EmailAndPassword(email:, password:)
  operation.post("/sign_in")
  |> set_json(schema.email_and_password_to_json(credentials))
}

pub fn sign_in_response(response: response.Response(BitArray)) {
  case response.status {
    200 | 201 ->
      case json.parse_bits(response.body, schema.session_decoder()) {
        Ok(session) -> Ok(session)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

pub fn sign_up_operation(email, password) {
  let credentials = schema.EmailAndPassword(email:, password:)
  operation.post("/sign_up")
  |> set_json(schema.email_and_password_to_json(credentials))
}

pub fn sign_out_operation(token) {
  operation.post("/sign_out")
  |> authenticate(token)
}

pub fn me_operation(token) {
  operation.get("/me")
  |> authenticate(token)
}

pub fn me_response(response: response.Response(BitArray)) {
  case response.status {
    200 ->
      case json.parse_bits(response.body, schema.account_decoder()) {
        Ok(session) -> Ok(session)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

// compute

/// Creating a box directly always requires a name
pub fn create_box_operation(token, name) {
  operation.post("/boxes")
  |> set_json(schema.create_box_to_json(schema.CreateBox(name:)))
  |> authenticate(token)
}

pub fn create_box_response(response: response.Response(BitArray)) {
  case response.status {
    201 ->
      case json.parse_bits(response.body, schema.named_box_decoder()) {
        Ok(session) -> Ok(session)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

pub fn box_revisions_operation(token, box_id) {
  operation.get("/boxes/" <> box_id <> "/revisions")
  |> authenticate(token)
}

pub fn box_revisions_response(response: response.Response(BitArray)) {
  case response.status {
    200 ->
      case json.parse_bits(response.body, schema.revisions_decoder()) {
        Ok(session) -> Ok(session)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

pub fn write_file_operation(token, box_id, previous, path, bytes) {
  let previous = option.unwrap(previous, 0) |> int.to_string
  let path =
    ["boxes", box_id, "revisions", previous, "files", ..path]
    // TODO use unixfs segements to path
    |> string.join("/")
  operation.post(path)
  |> operation.set_body(bytes)
  |> authenticate(token)
}

pub fn write_file_response(response: response.Response(BitArray)) {
  case response.status {
    201 ->
      case json.parse_bits(response.body, schema.revision_decoder()) {
        Ok(revision) -> Ok(revision)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

pub fn delete_entry_operation(token, box_id, previous, path) {
  let previous = option.unwrap(previous, 0) |> int.to_string
  let path =
    ["boxes", box_id, "revisions", previous, "delete", ..path]
    // TODO use unixfs segements to path
    |> string.join("/")
  operation.post(path)
  |> authenticate(token)
}

pub fn delete_entry_response(response: response.Response(BitArray)) {
  case response.status {
    201 ->
      case json.parse_bits(response.body, schema.revision_decoder()) {
        Ok(revision) -> Ok(revision)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

// secrets

pub fn list_secrets_operation(token) {
  operation.get("/secrets")
  |> authenticate(token)
}

pub fn list_secrets_response(response: response.Response(BitArray)) {
  case response.status {
    200 ->
      case json.parse_bits(response.body, schema.secrets_decoder()) {
        Ok(secrets) -> Ok(secrets)
        Error(_) -> Error("failed to decode")
      }
    _ -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

/// A name is upper case letters, digits and underscores.
pub fn set_secret_operation(token, name, value) {
  operation.Operation(..operation.get("/secrets/" <> name), method: http.Put)
  |> operation.set_body(<<value:utf8>>)
  |> authenticate(token)
}

pub fn delete_secret_operation(token, name) {
  operation.Operation(..operation.get("/secrets/" <> name), method: http.Delete)
  |> authenticate(token)
}

// terminals

/// Attach a terminal to the box, code is sent to it with a submission.
pub fn attach_terminal_operation(token, box) {
  operation.post("/boxes/" <> box <> "/terminals")
  |> authenticate(token)
}

/// The terminal, without code.
pub fn attach_terminal_response(response: response.Response(BitArray)) {
  expect(response, 201, schema.terminal_decoder())
}

pub fn list_terminals_operation(token, box) {
  operation.get("/boxes/" <> box <> "/terminals")
  |> authenticate(token)
}

pub fn list_terminals_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.terminals_decoder())
}

/// The terminal and each piece of code sent to it.
pub fn get_terminal_operation(token, id) {
  operation.get("/terminals/" <> id)
  |> authenticate(token)
}

pub fn get_terminal_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.terminal_decoder())
}

/// Run code in the terminal, with the variables of earlier code.
/// The cursor is the sequence of the terminal's last event the caller has seen.
pub fn submit_operation(token, id, cursor, submission) {
  operation.post("/terminals/" <> id <> "/submissions")
  |> authenticate(token)
  |> set_json(schema.send_code_to_json(schema.SendCode(cursor:, submission:)))
}

/// The submission is accepted once it is recorded, this is its event's sequence.
/// What the code returns is streamed with the terminal's events.
pub fn submit_response(response: response.Response(BitArray)) {
  expect(response, 202, schema.cursor_decoder())
}

/// The events of the terminal after the cursor, then each event as it is recorded, as server-sent events.
pub fn terminal_events_operation(token, id, cursor) {
  operation.get("/terminals/" <> id <> "/events")
  |> operation.set_query([#("after", int.to_string(cursor))])
  |> authenticate(token)
}

/// OpenTelemetry spans for the terminal as OTLP JSON.
pub fn terminal_trace_operation(token, id) {
  operation.get("/terminals/" <> id <> "/trace")
  |> authenticate(token)
}

/// The sequence and the event of a streamed event of a terminal.
pub fn terminal_event(
  id: option.Option(String),
  name: option.Option(String),
  data: String,
) -> Result(#(Int, schema.TerminalEvent), String) {
  use sequence <- result.try(
    option.to_result(id, Nil)
    |> result.try(int.parse)
    |> result.replace_error("the event has no sequence"),
  )
  let decoder = schema.terminal_event_decoder(option.unwrap(name, ""))
  use event <- result.map(
    json.parse(data, decoder) |> result.replace_error("failed to decode"),
  )
  #(sequence, event)
}

/// Stop the code running in the terminal.
pub fn halt_terminal_operation(token, id) {
  operation.post("/terminals/" <> id <> "/halt")
  |> authenticate(token)
}

/// Clear the variables of the code sent to the terminal.
pub fn clear_terminal_operation(token, id, cursor) {
  operation.post("/terminals/" <> id <> "/clear")
  |> authenticate(token)
  |> set_json(schema.cursor_to_json(schema.Cursor(cursor)))
}

/// The cursor to send the next code after.
pub fn clear_terminal_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.cursor_decoder())
}

// chats

pub fn llms_operation(token) {
  operation.get("/llms")
  |> authenticate(token)
}

pub fn llms_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.llms_decoder())
}

/// Start a chat in the box by sending the llm a message, the response is after the llm replies.
pub fn start_chat_operation(token, box, llm, message) {
  operation.post("/boxes/" <> box <> "/chats")
  |> authenticate(token)
  |> set_json(schema.start_chat_to_json(schema.StartChat(llm:, message:)))
}

pub fn start_chat_response(response: response.Response(BitArray)) {
  expect(response, 201, schema.chat_decoder())
}

pub fn list_chats_operation(token, box) {
  operation.get("/boxes/" <> box <> "/chats")
  |> authenticate(token)
}

pub fn list_chats_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.chats_decoder())
}

pub fn get_chat_operation(token, id) {
  operation.get("/chats/" <> id)
  |> authenticate(token)
}

pub fn get_chat_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.chat_decoder())
}

/// Send a message to the chat.
/// The response is the reply, or `202` if the chat was replying and the message is part of that reply.
pub fn send_message_operation(token, id, message) {
  operation.post("/chats/" <> id <> "/messages")
  |> authenticate(token)
  |> set_json(schema.send_message_to_json(schema.SendMessage(message:)))
}

pub fn send_message_response(response: response.Response(BitArray)) {
  case response.status {
    202 -> Ok(option.None)
    _ ->
      expect(response, 200, schema.reply_decoder()) |> result.map(option.Some)
  }
}

pub fn cancel_chat_operation(token, id) {
  operation.post("/chats/" <> id <> "/cancel")
  |> authenticate(token)
}

/// OpenTelemetry spans for the chat as OTLP JSON.
pub fn chat_trace_operation(token, id) {
  operation.get("/chats/" <> id <> "/trace")
  |> authenticate(token)
}

pub fn arriving_operation(token, id) {
  operation.get("/chats/" <> id <> "/arriving")
  |> authenticate(token)
}

pub fn arriving_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.arriving_decoder())
}

/// A file of a box by the root of its files, served in a sandbox with its own origin.
/// Artifacts are public, a root is only known to those who can read the box.
pub fn read_artifact_operation(box, root, path) {
  operation.get("/artifacts/" <> box <> "/" <> root <> path)
}

// The body of a response with the status.
fn expect(response: response.Response(BitArray), status, decoder) {
  case response.status == status {
    True ->
      json.parse_bits(response.body, decoder)
      |> result.replace_error("failed to decode")
    False -> Error("unexpected status: " <> int.to_string(response.status))
  }
}

fn authenticate(operation, token) {
  operation
  |> operation.set_header("Authorization", "Bearer " <> token)
}

fn set_json(request, data) {
  request
  |> operation.set_header("content-type", "application/json")
  |> operation.set_body(<<json.to_string(data):utf8>>)
}
