import cloud/apex/api/schema
import gleam/http/response
import gleam/int
import gleam/json
import gleam/option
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

fn authenticate(operation, token) {
  operation
  |> operation.set_header("Authorization", "Bearer " <> token)
}

fn set_json(request, data) {
  request
  |> operation.set_header("content-type", "application/json")
  |> operation.set_body(<<json.to_string(data):utf8>>)
}
