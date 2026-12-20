import cloud/apex/api/schema
import cloud/storage/data/providers
import gleam/dynamic/decode
import gleam/http
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import gleam/uri
import ogre/operation
import unixfs/mfs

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
  operation.post(file_operation_path(box_id, previous, "files", path))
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
  operation.post(file_operation_path(box_id, previous, "delete", path))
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

fn file_operation_path(box_id, previous, action, path: List(mfs.Segment)) {
  let previous = option.unwrap(previous, 0) |> int.to_string
  let path =
    list.map(path, fn(segment) {
      uri.percent_encode(mfs.segment_to_string(segment))
    })
  "/"
  <> string.join(["boxes", box_id, "revisions", previous, action, ..path], "/")
}

// artifacts

/// Publish the directory at the path of the box.
pub fn publish_artifact_operation(token, box, path) {
  operation.post("/boxes/" <> box <> "/artifacts")
  |> authenticate(token)
  |> set_json(schema.publish_artifact_to_json(schema.PublishArtifact(path:)))
}

pub fn publish_artifact_response(response: response.Response(BitArray)) {
  expect(response, 201, schema.artifact_decoder())
}

pub fn list_artifacts_operation(token, box) {
  operation.get("/boxes/" <> box <> "/artifacts")
  |> authenticate(token)
}

pub fn list_artifacts_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.artifacts_decoder())
}

pub fn unpublish_artifact_operation(token, id) {
  operation.Operation(..operation.get("/artifacts/" <> id), method: http.Delete)
  |> authenticate(token)
}

// secrets

pub fn list_secrets_operation(token) {
  operation.get("/secrets")
  |> authenticate(token)
}

pub fn list_secrets_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.secrets_decoder())
}

/// A name is upper case letters, digits and underscores.
pub fn set_secret_operation(token, name, value) {
  operation.put("/secrets/" <> name)
  |> operation.set_body(<<value:utf8>>)
  |> authenticate(token)
}

pub fn delete_secret_operation(token, name) {
  operation.Operation(..operation.get("/secrets/" <> name), method: http.Delete)
  |> authenticate(token)
}

// providers

pub fn list_providers_operation(token) {
  operation.get("/providers")
  |> authenticate(token)
}

pub fn list_providers_response(response: response.Response(BitArray)) {
  expect(response, 200, schema.providers_decoder())
}

/// Add an llm provider to the organisation, or replace the provider with the name.
pub fn set_provider_operation(token, provider: providers.Provider) {
  operation.put("/providers/" <> provider.name)
  |> authenticate(token)
  |> set_json(providers.to_json(provider.provider))
}

pub fn delete_provider_operation(token, name) {
  operation.Operation(
    ..operation.get("/providers/" <> name),
    method: http.Delete,
  )
  |> authenticate(token)
}

// terminals

pub fn attach_terminal_operation(token, box) {
  operation.post("/boxes/" <> box <> "/terminals") |> authenticate(token)
}

pub fn attach_terminal_response(response) {
  expect(response, 201, schema.terminal_decoder())
}

pub fn list_terminals_operation(token, box) {
  operation.get("/boxes/" <> box <> "/terminals") |> authenticate(token)
}

pub fn list_terminals_response(response) {
  expect(response, 200, schema.terminals_decoder())
}

pub fn get_terminal_operation(token, id) {
  operation.get("/terminals/" <> id) |> authenticate(token)
}

pub fn get_terminal_response(response) {
  expect(response, 200, schema.terminal_status_decoder())
}

pub fn get_turns_operation(token, id, offset) {
  operation.get("/terminals/" <> id <> "/turns")
  |> operation.set_query([#("offset", int.to_string(offset))])
  |> authenticate(token)
}

pub fn get_turns_response(response) {
  expect(response, 200, schema.turns_decoder())
}

pub fn submit_operation(token, id, cursor, code) {
  operation.post("/terminals/" <> id <> "/submissions")
  |> authenticate(token)
  |> set_json(schema.submission_to_json(schema.Submission(cursor:, code:)))
}

pub fn submit_response(response) {
  expect_status(response, 202)
}

pub fn halt_terminal_operation(token, id) {
  operation.post("/terminals/" <> id <> "/halt") |> authenticate(token)
}

pub fn halt_terminal_response(response) {
  expect_status(response, 204)
}

// chats

/// Start a chat in the box with the model of the organisation's llm provider named `provider`,
/// the llm's code runs with the box's policy named `policy`.
pub fn start_chat_operation(token, box, provider, model, policy) {
  operation.post("/boxes/" <> box <> "/chats")
  |> authenticate(token)
  |> set_json(
    schema.start_chat_to_json(schema.StartChat(provider:, model:, policy:)),
  )
}

pub fn start_chat_response(response) {
  expect(response, 201, schema.chat_decoder())
}

pub fn list_chats_operation(token, box) {
  operation.get("/boxes/" <> box <> "/chats") |> authenticate(token)
}

pub fn list_chats_response(response) {
  expect(response, 200, schema.chats_decoder())
}

pub fn get_chat_operation(token, id) {
  operation.get("/chats/" <> id) |> authenticate(token)
}

pub fn get_chat_response(response) {
  expect(response, 200, schema.chat_status_decoder())
}

pub fn get_messages_operation(token, id, offset) {
  operation.get("/chats/" <> id <> "/messages")
  |> operation.set_query([#("offset", int.to_string(offset))])
  |> authenticate(token)
}

pub fn get_messages_response(response) {
  expect(response, 200, schema.messages_decoder())
}

/// Send a message to the chat, read its messages for the reply.
pub fn send_message_operation(token, id, message) {
  operation.post("/chats/" <> id <> "/messages")
  |> authenticate(token)
  |> set_json(schema.send_message_to_json(schema.SendMessage(message:)))
}

pub fn send_message_response(response) {
  expect_status(response, 202)
}

/// Send a message once the chat would otherwise stop.
pub fn follow_up_operation(token, id, message) {
  operation.post("/chats/" <> id <> "/follow_ups")
  |> authenticate(token)
  |> set_json(schema.send_message_to_json(schema.SendMessage(message:)))
}

pub fn follow_up_response(response) {
  expect_status(response, 202)
}

/// Stop the chat replying.
pub fn stop_chat_operation(token, id) {
  operation.post("/chats/" <> id <> "/stop") |> authenticate(token)
}

pub fn stop_chat_response(response) {
  expect(response, 200, schema.chat_status_decoder())
}

/// Make the request of a reply that failed again.
pub fn retry_chat_operation(token, id) {
  operation.post("/chats/" <> id <> "/retry") |> authenticate(token)
}

pub fn retry_chat_response(response) {
  expect(response, 200, schema.chat_status_decoder())
}

fn expect_status(response: response.Response(BitArray), status) {
  case response.status == status {
    True -> Ok(Nil)
    False -> {
      let reason =
        json.parse_bits(response.body, decode.at(["reason"], decode.string))
        |> result.unwrap("unexpected status")
      Error(int.to_string(response.status) <> ": " <> reason)
    }
  }
}

fn expect(response: response.Response(BitArray), status, decoder) {
  use Nil <- result.try(expect_status(response, status))
  json.parse_bits(response.body, decoder)
  |> result.replace_error("failed to decode")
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
