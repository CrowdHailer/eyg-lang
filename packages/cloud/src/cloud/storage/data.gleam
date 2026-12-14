import cloud/storage/data/auth_sessions
import cloud/storage/data/box
import cloud/storage/data/members
import cloud/storage/data/organisations
import cloud/storage/data/terminals
import cloud/storage/data/users
import eyg/hub/schema
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import multiformats/cid/v1
import pog
import youid/uuid

pub type InsertEvent {
  InsertEvent(
    organisation: String,
    entity: String,
    entity_id: String,
    kind: String,
    payload: json.Json,
    previous_seq: Option(Int),
  )
}

/// Append a trusted event to its entity stream at the given version.
fn append_event(conn, organisation, event, previous) {
  organisations.insert_event(event, previous, organisation)
  |> pog.execute(conn)
  |> result.try(expected)
}

pub fn organisation_sequence(
  conn: pog.Connection,
  organisation: String,
) -> Result(Option(Int), pog.QueryError) {
  organisations.current_sequence(organisation)
  |> pog.execute(conn)
  |> result.try(single)
}

fn organisation_event(event) {
  organisations.OrganisationEvent(
    kind: organisations.event_kind(event),
    payload: organisations.event_to_json(event),
  )
}

pub fn set_member_role(conn, organisation, user_id, role, previous) {
  organisations.MemberRoleSet(user_id:, role:)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
}

pub fn remove_member(conn, organisation, user_id, previous) {
  organisations.MemberRemoved(user_id:)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
}

pub fn member_role(
  conn,
  organisation,
  user_id,
) -> Result(Option(members.Role), pog.QueryError) {
  members.role(organisation, user_id)
  |> pog.execute(conn)
  |> result.try(single)
}

/// The user's current organisations and roles, across all organisations.
pub fn member_roles(conn, user_id) {
  members.roles(user_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// Create a named box with no filesystem revisions and return its ID.
pub fn create_box(conn, organisation, name, previous) {
  let box_id = uuid.to_string(uuid.v4())
  organisations.BoxRenamed(box_id:, name:)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
  |> result.replace(Box(
    organisation:,
    id: box_id,
    name: Some(name),
    seq: None,
    root: None,
  ))
}

// TODO move this, and box queries, to a box module
pub type Box {
  Box(
    organisation: String,
    id: String,
    name: Option(String),
    // If a box is named but with no file system events it will have a NULL seq
    seq: Option(Int),
    root: Option(v1.Cid),
  )
}

fn box_decoder() -> decode.Decoder(Box) {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use name <- decode.field(2, decode.optional(decode.string))
  use seq <- decode.field(3, decode.optional(decode.int))
  use root <- decode.field(4, decode.optional(schema.cid_decoder()))
  decode.success(Box(organisation:, id:, name:, seq:, root:))
}

pub fn list_boxes(conn, organisation) {
  "SELECT organisation, id, name, seq, root
FROM current_boxes 
WHERE organisation = $1
ORDER BY latest_event_seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning(box_decoder())
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn get_box(conn, organisation, box_id) {
  "SELECT organisation, id, name, seq, root
FROM current_boxes
WHERE organisation = $1
AND id = $2
ORDER BY latest_event_seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(box_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

pub type Revision {
  Revision(seq: Int, root: v1.Cid)
}

fn revision_decoder() -> decode.Decoder(Revision) {
  use seq <- decode.field(0, decode.int)
  use root <- decode.field(1, schema.cid_decoder())
  decode.success(Revision(seq:, root:))
}

const filesystem_revisions =
  "SELECT seq, payload ->> 'root'
FROM organisation_events
WHERE organisation = $1
AND entity_type = 'box'
AND entity_id = $2
AND kind = 'filesystem_updated'
AND payload ->> 'root' IS NOT NULL"

pub fn get_box_revisions(conn, organisation, box_id) {
  pog.query(filesystem_revisions <> " ORDER BY seq DESC")
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(revision_decoder())
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn get_box_revision(conn, organisation, box_id, seq) {
  pog.query(filesystem_revisions <> " AND seq = $3")
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.parameter(pog.int(seq))
  |> pog.returning(revision_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

pub fn box_terminals(conn, organisation, box_id) {
  terminals.for_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn terminal_history(conn, organisation, terminal_id) {
  terminals.history(organisation, terminal_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn append_terminal_event(conn, organisation, event, terminal_id, previous) {
  event
  |> terminal_event(terminal_id)
  |> append_event(conn, organisation, _, previous)
}

pub fn sign_up_user(conn, email, encoded_hash) {
  let user_id = uuid.to_string(uuid.v4())
  users.create_with_password(user_id, email, encoded_hash)
  |> pog.execute(conn)
  |> result.try(expected)
}

pub fn password_credential(conn, email) {
  users.password_credential(email)
  |> pog.execute(conn)
  |> result.try(single)
}

pub fn create_auth_session(conn, user_id, verified_hash, token_hash) {
  auth_sessions.create(user_id, verified_hash, token_hash)
  |> pog.execute(conn)
  |> result.try(single)
}

pub fn revoke_auth_session(conn, token_hash) {
  auth_sessions.delete(token_hash)
  |> pog.execute(conn)
  |> result.map(fn(_) { Nil })
}

pub fn auth_session_user(conn, token_hash) {
  auth_sessions.user(token_hash)
  |> pog.execute(conn)
  |> result.try(single)
}

fn expected(returned: pog.Returned(_)) {
  case returned.rows {
    [item] -> Ok(item)
    _ -> Error(pog.UnexpectedResultType([]))
  }
}

fn single(returned: pog.Returned(_)) {
  case returned.rows {
    [] -> Ok(None)
    [item] -> Ok(Some(item))
    _ -> Error(pog.UnexpectedResultType([]))
  }
}

fn box_event(event: box.Event, box_id) {
  organisations.EntityEvent(
    entity_type: "box",
    entity_id: box_id,
    kind: box.event_kind(event),
    payload: box.event_to_json(event),
  )
}

fn terminal_event(event: terminals.Event, box_id) {
  organisations.EntityEvent(
    entity_type: "terminal",
    entity_id: box_id,
    kind: terminals.event_kind(event),
    payload: terminals.event_to_json(event),
  )
}

/// previous is optional so a new unnamed box can be created by updating the file system.
pub fn update_filesystem(conn, organisation, box_id, previous, new) {
  box.FilesystemUpdated(root: new)
  |> box_event(box_id)
  |> append_event(conn, organisation, _, previous)
}
