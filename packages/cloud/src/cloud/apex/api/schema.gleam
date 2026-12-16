//// Laid out similar to how oas_generator would create it, but currently managed by hand

import cloud/compute/ephemeral.{type Turn, Turn}
import cloud/storage/data/artifacts
import cloud/storage/data/box
import cloud/storage/data/providers
import eyg/hub/schema
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option, None, Some}
import multiformats/cid/v1
import unixfs/mfs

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

pub type Terminal {
  Terminal(id: String, box: String, cursor: Int)
}

pub fn terminal_decoder() -> decode.Decoder(Terminal) {
  use id <- decode.field("id", decode.string)
  use box <- decode.field("box", decode.string)
  use cursor <- decode.field("cursor", decode.int)

  decode.success(Terminal(id:, box:, cursor:))
}

pub fn terminal_to_json(terminal: Terminal) -> json.Json {
  let Terminal(id:, box:, cursor:) = terminal
  json.object([
    #("id", json.string(id)),
    #("box", json.string(box)),
    #("cursor", json.int(cursor)),
  ])
}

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

pub type TerminalStatus {
  TerminalStatus(working: Bool, cursor: Int)
}

pub fn turns_to_json(turns: List(Turn)) -> json.Json {
  json.object([
    #(
      "turns",
      json.array(turns, fn(turn) {
        let outcome = case turn.outcome {
          None -> #("finished", json.bool(False))
          Some(Ok(value)) -> #("value", json.string(value))
          Some(Error(reason)) -> #("error", json.string(reason))
        }
        json.object([#("code", json.string(turn.code)), outcome])
      }),
    ),
  ])
}

pub fn turns_decoder() -> decode.Decoder(List(Turn)) {
  decode.at(["turns"], decode.list(turn_decoder()))
}

fn turn_decoder() {
  use code <- decode.field("code", decode.string)
  use finished <- decode.optional_field("finished", True, decode.bool)
  case finished {
    False -> decode.success(Turn(code:, outcome: None))
    True -> {
      use outcome <- decode.then(
        decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
          decode.at(["error"], decode.string) |> decode.map(Error),
        ]),
      )
      decode.success(Turn(code:, outcome: Some(outcome)))
    }
  }
}

pub fn terminal_status_decoder() -> decode.Decoder(TerminalStatus) {
  use working <- decode.field("working", decode.bool)
  use cursor <- decode.field("cursor", decode.int)
  decode.success(TerminalStatus(working:, cursor:))
}

pub fn terminal_status_to_json(status: TerminalStatus) -> json.Json {
  json.object([
    #("working", json.bool(status.working)),
    #("cursor", json.int(status.cursor)),
  ])
}

pub type Submission {
  Submission(cursor: Int, code: String)
}

pub fn submission_decoder() -> decode.Decoder(Submission) {
  use cursor <- decode.field("cursor", decode.int)
  use code <- decode.field("code", decode.string)
  decode.success(Submission(cursor:, code:))
}

pub fn submission_to_json(submission: Submission) -> json.Json {
  json.object([
    #("cursor", json.int(submission.cursor)),
    #("code", json.string(submission.code)),
  ])
}

pub type Revisions {
  Revisions(revisions: List(box.Revision))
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

pub fn revision_decoder() -> decode.Decoder(box.Revision) {
  use seq <- decode.field("seq", decode.int)
  use root <- decode.field("root", schema.cid_decoder())
  decode.success(box.Revision(seq:, root:))
}

pub fn revision_to_json(revision: box.Revision) -> json.Json {
  let box.Revision(seq:, root:) = revision
  json.object([
    #("seq", json.int(seq)),
    #("root", json.string(v1.to_string(root))),
  ])
}

/// Publish the directory at the path of a box as an artifact.
pub type PublishArtifact {
  PublishArtifact(path: List(mfs.Segment))
}

pub fn publish_artifact_decoder() -> decode.Decoder(PublishArtifact) {
  use path <- decode.field("path", mfs.unixfs_path_decoder())
  decode.success(PublishArtifact(path:))
}

pub fn publish_artifact_to_json(publish: PublishArtifact) -> json.Json {
  let path = mfs.path_to_string(publish.path)
  json.object([#("path", json.string(path))])
}

pub fn artifact_decoder() -> decode.Decoder(artifacts.Artifact) {
  use organisation <- decode.field("organisation", decode.string)
  use id <- decode.field("id", decode.string)
  use box_id <- decode.field("box_id", decode.string)
  use path <- decode.field("path", mfs.unixfs_path_decoder())
  use seq <- decode.field("seq", decode.int)
  decode.success(artifacts.Artifact(organisation:, id:, box_id:, path:, seq:))
}

pub fn artifact_to_json(artifact: artifacts.Artifact) -> json.Json {
  let artifacts.Artifact(organisation:, id:, box_id:, path:, seq:) = artifact
  json.object([
    #("organisation", json.string(organisation)),
    #("id", json.string(id)),
    #("box_id", json.string(box_id)),
    #("path", json.string(mfs.path_to_string(path))),
    #("seq", json.int(seq)),
  ])
}

pub type Artifacts {
  Artifacts(artifacts: List(artifacts.Artifact))
}

pub fn artifacts_decoder() -> decode.Decoder(Artifacts) {
  use artifacts <- decode.field("artifacts", decode.list(artifact_decoder()))
  decode.success(Artifacts(artifacts:))
}

pub fn artifacts_to_json(artifacts: Artifacts) -> json.Json {
  json.object([
    #("artifacts", json.array(artifacts.artifacts, artifact_to_json)),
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

/// The llm providers of the organisation, in order of name.
/// Each is `{"name": ..., "provider": ...}`, a provider is `{"api": "ollama", "origin": ..., "model": ..., "secret": ...}` or `{"api": "mistral", "model": ..., "secret": ...}`,
/// its secret is the name of the organisation's secret that is the key for its api.
pub type Providers {
  Providers(providers: List(providers.Provider))
}

pub fn providers_decoder() -> decode.Decoder(Providers) {
  use providers <- decode.field(
    "providers",
    decode.list(providers.provider_decoder()),
  )
  decode.success(Providers(providers:))
}

pub fn providers_to_json(providers: Providers) -> json.Json {
  json.object([
    #("providers", json.array(providers.providers, providers.provider_to_json)),
  ])
}
