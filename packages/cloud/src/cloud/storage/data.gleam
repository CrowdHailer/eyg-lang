import cloud/storage/data/auth_sessions
import cloud/storage/data/members
import cloud/storage/data/users
import gleam/dynamic
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import multiformats/cid/v1
import pog
import youid/uuid

pub type Event {
  BoxRenamed(box_id: String, name: String)
  BoxFilesystemUpdated(box_id: String, root: v1.Cid)
  SecretSet(name: String, value: String)
  SecretDeleted(name: String)
  MemberRoleSet(user_id: String, role: members.Role)
  MemberRemoved(user_id: String)
}

fn to_row(
  event: Event,
  organisation: String,
  previous_seq: Option(Int),
) -> InsertEvent {
  let #(entity, entity_id, kind, payload) = case event {
    BoxRenamed(box_id:, name:) -> #(
      "box_registry",
      organisation,
      "rename",
      json.object([#("box", json.string(box_id)), #("name", json.string(name))]),
    )
    BoxFilesystemUpdated(box_id:, root:) -> #(
      "box",
      box_id,
      "filesystem_updated",
      json.object([#("root", json.string(v1.to_string(root)))]),
    )
    SecretSet(name:, value:) -> #(
      "secrets",
      organisation,
      "set",
      json.object([#("name", json.string(name)), #("value", json.string(value))]),
    )
    SecretDeleted(name:) -> #(
      "secrets",
      organisation,
      "delete",
      json.object([#("name", json.string(name))]),
    )
    MemberRoleSet(user_id:, role:) -> #(
      "self",
      organisation,
      "member_role_set",
      json.object([
        #("user_id", json.string(user_id)),
        #("role", json.string(members.role_to_string(role))),
      ]),
    )
    MemberRemoved(user_id:) -> #(
      "self",
      organisation,
      "member_removed",
      json.object([#("user_id", json.string(user_id))]),
    )
  }
  InsertEvent(
    organisation:,
    entity:,
    entity_id:,
    kind:,
    payload:,
    previous_seq:,
  )
}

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

pub type Row {
  Row(
    organisation: String,
    entity: String,
    entity_id: String,
    kind: String,
    seq: Int,
    previous: Option(Int),
    payload: dynamic.Dynamic,
  )
}

fn insert_event(
  event: Event,
  previous: Option(Int),
  organisation: String,
) -> pog.Query(Row) {
  let row = to_row(event, organisation, previous)
  {
    "INSERT INTO organisation_events (organisation, entity_type, entity_id, kind, previous_seq, payload)
  VALUES ($1, $2, $3, $4, $5, $6::jsonb)
  RETURNING organisation, entity_type, entity_id, kind, seq, previous_seq, payload::TEXT, (EXTRACT(EPOCH FROM recorded_at) * 1000000)::BIGINT"
  }
  |> pog.query()
  |> pog.parameter(pog.text(row.organisation))
  |> pog.parameter(pog.text(row.entity))
  |> pog.parameter(pog.text(row.entity_id))
  |> pog.parameter(pog.text(row.kind))
  |> pog.parameter(pog.nullable(pog.int, row.previous_seq))
  |> pog.parameter(pog.text(json.to_string(row.payload)))
  |> pog.returning(row_decoder())
}

fn row_decoder() -> decode.Decoder(Row) {
  use organisation <- decode.field(0, decode.string)
  use entity <- decode.field(1, decode.string)
  use entity_id <- decode.field(2, decode.string)
  use kind <- decode.field(3, decode.string)
  use seq <- decode.field(4, decode.int)
  use previous <- decode.field(5, decode.optional(decode.int))
  use payload <- decode.field(6, decode.dynamic)
  decode.success(Row(
    organisation:,
    entity:,
    entity_id:,
    kind:,
    seq:,
    previous:,
    payload:,
  ))
}

/// Append a trusted event to its entity stream at the given version.
/// It conflicts if another event already follows `previous`, see `is_conflict`.
pub fn append_event(conn, organisation, event, previous) {
  insert_event(event, previous, organisation)
  |> pog.execute(conn)
  |> result.try(expected)
}

pub fn member_role(
  conn,
  organisation,
  user_id,
) -> Result(Option(members.Role), pog.QueryError) {
  members.role(organisation, user_id)
  |> pog.execute(conn)
  |> result.try(alread_optional)
}

/// Create a box with an empty file system root.
pub fn create_box(conn, organisation, name, previous) {
  let box_id = uuid.to_string(uuid.v4())
  append_event(conn, organisation, BoxRenamed(box_id:, name:), previous)
}

pub type Box {
  Box(
    organisation: String,
    id: String,
    name: Option(String),
    // If a box is named but with no file system events it will have a NULL seq
    seq: Option(Int),
    root: Option(String),
  )
}

fn box_decoder() -> decode.Decoder(Box) {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use name <- decode.field(2, decode.optional(decode.string))
  use seq <- decode.field(3, decode.optional(decode.int))
  use root <- decode.field(4, decode.optional(decode.string))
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

fn alread_optional(returned: pog.Returned(_)) {
  case returned.rows {
    [] -> Ok(None)
    [item] -> Ok(item)
    _ -> Error(pog.UnexpectedResultType([]))
  }
}

/// previous is optional so a new unnamed box can be created by updating the file system.
pub fn update_filesystem(conn, organisation, box_id, previous, new) {
  append_event(
    conn,
    organisation,
    BoxFilesystemUpdated(box_id:, root: new),
    previous,
  )
}

/// Record the event after the latest event of its entity, whichever it is.
/// It conflicts if another writer records an event of the entity at the same time.
pub fn append_after_latest(conn, organisation, event) {
  let row = to_row(event, organisation, None)
  "INSERT INTO organisation_events (organisation, entity_type, entity_id, kind, previous_seq, payload)
  SELECT $1, $2, $3, $4,
    (SELECT max(seq) FROM organisation_events WHERE organisation = $1 AND entity_type = $2 AND entity_id = $3),
    $5::jsonb
  RETURNING organisation, entity_type, entity_id, kind, seq, previous_seq, payload::TEXT"
  |> pog.query()
  |> pog.parameter(pog.text(row.organisation))
  |> pog.parameter(pog.text(row.entity))
  |> pog.parameter(pog.text(row.entity_id))
  |> pog.parameter(pog.text(row.kind))
  |> pog.parameter(pog.text(json.to_string(row.payload)))
  |> pog.returning(row_decoder())
  |> pog.execute(conn)
  |> result.try(expected)
}

/// Whether a query failed because another writer extended the same version of an entity first.
pub fn is_conflict(error: pog.QueryError) -> Bool {
  case error {
    pog.ConstraintViolated(constraint: "entity_version_conflict", ..) -> True
    _ -> False
  }
}

// The sequence of the latest event of an entity, an entity with no events has none.
fn version(conn, organisation, entity_type, entity_id) {
  "SELECT max(seq) FROM organisation_events
WHERE organisation = $1 AND entity_type = $2 AND entity_id = $3"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(entity_type))
  |> pog.parameter(pog.text(entity_id))
  |> pog.returning(decode.field(0, decode.optional(decode.int), decode.success))
  |> pog.execute(conn)
  |> result.try(expected)
}

/// Name an existing box, such as a box that is a clone, see `create_box`.
pub fn rename_box(conn, organisation, box_id, name, previous) {
  let event = BoxRenamed(box_id:, name:)
  append_event(conn, organisation, event, previous)
}

/// The sequence of the latest event of the organisation's box registry, the `previous` a new name is added after.
pub fn box_registry_version(conn, organisation) {
  version(conn, organisation, "box_registry", organisation)
}

/// Every name ever given to a box of the organisation.
pub fn box_names(conn, organisation) {
  "SELECT DISTINCT payload->>'name' FROM organisation_events
WHERE organisation = $1 AND entity_type = 'box_registry' AND entity_id = $1 AND kind = 'rename'"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning(decode.field(0, decode.string, decode.success))
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The box as it was after its file system event `seq`.
pub fn get_box_at(conn, organisation, box_id, seq) {
  "SELECT e.organisation, e.entity_id, b.name, e.seq, e.payload->>'root'
FROM organisation_events e
LEFT JOIN current_boxes b ON b.organisation = e.organisation AND b.id = e.entity_id
WHERE e.organisation = $1
AND e.entity_type = 'box'
AND e.entity_id = $2
AND e.seq = $3"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.parameter(pog.int(seq))
  |> pog.returning(box_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

/// Add a secret to the organisation, or replace the secret with the same name.
/// A value stays in the event that set it, deleting a secret only stops it being read.
pub fn set_secret(conn, organisation, name, value) {
  append_after_latest(conn, organisation, SecretSet(name:, value:))
}

pub fn delete_secret(conn, organisation, name) {
  append_after_latest(conn, organisation, SecretDeleted(name:))
}

/// Every secret of the organisation with its value, in order of name.
pub fn secrets(conn, organisation) {
  "SELECT name, value FROM (
  SELECT DISTINCT ON (payload->>'name') payload->>'name' AS name, kind, payload->>'value' AS value
  FROM organisation_events
  WHERE organisation = $1 AND entity_type = 'secrets' AND entity_id = $1
  ORDER BY payload->>'name', seq DESC
) latest
WHERE kind = 'set'
ORDER BY name"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning({
    use name <- decode.field(0, decode.string)
    use value <- decode.field(1, decode.string)
    decode.success(#(name, value))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The box that a `rename` event names, such as the row `create_box` returns.
pub fn renamed_box(row: Row) -> Result(String, Nil) {
  use payload <- result.try(
    decode.run(row.payload, decode.string) |> result.replace_error(Nil),
  )
  json.parse(payload, decode.field("box", decode.string, decode.success))
  |> result.replace_error(Nil)
}
