//// Laid out similar to how oas_generator would create it, but currently managed by hand

import cloud/storage/data
import eyg/hub/schema
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option}
import multiformats/cid/v1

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
    root: Option(v1.Cid),
  )
}

pub fn named_box_decoder() -> decode.Decoder(NamedBox) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use seq <- decode.field("seq", decode.optional(decode.int))
  use root <- decode.field("root", decode.optional(schema.cid_decoder()))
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
      option.Some(value) -> json.string(v1.to_string(value))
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
  use root <- decode.field("root", schema.cid_decoder())
  decode.success(data.Revision(seq:, root:))
}

pub fn revision_to_json(revision: data.Revision) -> json.Json {
  let data.Revision(seq:, root:) = revision
  json.object([
    #("seq", json.int(seq)),
    #("root", json.string(v1.to_string(root))),
  ])
}
