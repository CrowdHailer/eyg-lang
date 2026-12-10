import cloud/storage/data/artifacts
import cloud/storage/data/auth_sessions
import cloud/storage/data/box
import cloud/storage/data/chats
import cloud/storage/data/members
import cloud/storage/data/organisations
import cloud/storage/data/providers
import cloud/storage/data/schedules
import cloud/storage/data/secrets
import cloud/storage/data/terminals
import cloud/storage/data/users
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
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
  |> result.replace(box.Box(
    organisation:,
    id: box_id,
    name: Some(name),
    seq: None,
    root: None,
  ))
}

pub fn list_boxes(conn, organisation) {
  box.list_boxes(organisation)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn get_box(conn, organisation, box_id) {
  box.get_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.try(single)
}

pub fn get_box_revisions(conn, organisation, box_id) {
  box.get_box_revisions(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn get_box_revision(conn, organisation, box_id, seq) {
  box.get_box_revision(organisation, box_id, seq)
  |> pog.execute(conn)
  |> result.try(single)
}

pub fn box_terminals(conn, organisation, box_id) {
  terminals.for_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The named boxes of every organisation.
pub fn all_named_boxes(conn) {
  box.all_named_boxes()
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The latest event of a schedule of a box, if it was seen.
pub fn get_schedule(conn, organisation, box_id, name) {
  schedules.latest(organisation, schedules.id(box_id, name))
  |> pog.execute(conn)
  |> result.try(single)
}

/// A schedule of a box is an entity of its own, its id is the box and the schedule's name.
pub fn append_schedule_event(
  conn,
  organisation,
  event,
  box_id,
  name,
  previous,
) {
  organisations.EntityEvent(
    entity_type: "schedule",
    entity_id: schedules.id(box_id, name),
    kind: schedules.event_kind(event),
    payload: schedules.event_to_json(event),
  )
  |> append_event(conn, organisation, _, previous)
}

/// The chats started in a box, the most recently started first.
pub fn box_chats(conn, organisation, box_id) {
  chats.for_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The events of a chat, oldest first, each with its sequence.
pub fn chat_history(conn, organisation, chat_id) {
  chats.history(organisation, chat_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn append_chat_event(conn, organisation, event, chat_id, previous) {
  organisations.EntityEvent(
    entity_type: "chat",
    entity_id: chat_id,
    kind: chats.event_kind(event),
    payload: chats.event_to_json(event),
  )
  |> append_event(conn, organisation, _, previous)
}

pub fn terminal_history(conn, organisation, terminal_id) {
  terminals.history(organisation, terminal_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// Whether a query failed because another writer extended the same version of an entity first.
pub fn is_conflict(error: pog.QueryError) -> Bool {
  case error {
    pog.ConstraintViolated(constraint: "entity_version_conflict", ..) -> True
    _ -> False
  }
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
  |> after_latest_user_event(conn)
  |> result.try(single)
}

pub fn revoke_auth_session(conn, token_hash) {
  auth_sessions.delete(token_hash)
  |> after_latest_user_event(conn)
  |> result.map(fn(_) { Nil })
}

pub fn record_sign_in_failed(conn, user_id) {
  users.sign_in_failed(user_id)
  |> after_latest_user_event(conn)
  |> result.map(fn(_) { Nil })
}

pub fn user_events(conn, user_id) {
  users.events(user_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

// An event of a user is recorded after their latest event. Another recorded at the same time conflicts,
// the query is run again after it. A conflict means the other was recorded, so this ends.
fn after_latest_user_event(query, conn) {
  case pog.execute(query, conn) {
    Error(pog.ConstraintViolated(constraint: "user_version_conflict", ..)) ->
      after_latest_user_event(query, conn)
    returned -> returned
  }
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

pub fn append_artifact_event(conn, organisation, event, artifact_id, previous) {
  organisations.EntityEvent(
    entity_type: "artifact",
    entity_id: artifact_id,
    kind: artifacts.event_kind(event),
    payload: artifacts.event_to_json(event),
  )
  |> append_event(conn, organisation, _, previous)
}

/// The published artifact with the id, in any organisation.
pub fn published_artifact(conn, artifact_id) {
  artifacts.published(artifact_id)
  |> pog.execute(conn)
  |> result.try(single)
}

/// The artifacts published from the box, with their paths.
pub fn box_artifacts(conn, organisation, box_id) {
  artifacts.for_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// Add a secret to the organisation, or replace the secret with the same name.
pub fn set_secret(conn, organisation, name, sealed, previous) {
  use conn <- secret_transaction(conn)
  use id <- result.try(
    secrets.insert(organisation, sealed)
    |> pog.execute(conn)
    |> result.try(expected),
  )
  use _ <- result.try(pog.execute(secrets.clear(organisation, name), conn))
  organisations.SecretSet(name:, id:)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
}

pub fn delete_secret(conn, organisation, name, previous) {
  use conn <- secret_transaction(conn)
  use cleared <- result.try(
    secrets.clear(organisation, name)
    |> pog.execute(conn)
    |> result.try(single),
  )
  case cleared {
    None -> Ok(Nil)
    Some(id) ->
      organisations.SecretDeleted(name:, id:)
      |> organisation_event()
      |> append_event(conn, organisation, _, previous)
      |> result.replace(Nil)
  }
}

// If the organisation stream has advanced, also roll back the ciphertext changes.
fn secret_transaction(conn, run) {
  pog.transaction(conn, run)
  |> result.map_error(fn(error) {
    case error {
      pog.TransactionQueryError(reason) | pog.TransactionRolledBack(reason) ->
        reason
    }
  })
}

/// Every secret of the organisation with its sealed value, in order of name.
pub fn secrets(conn, organisation) {
  secrets.list(organisation)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// Add an llm provider to the organisation, or replace the provider with the same name.
pub fn set_provider(conn, organisation, provider, previous) {
  organisations.ProviderSet(provider)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
}

pub fn delete_provider(conn, organisation, name, previous) {
  organisations.ProviderDeleted(name:)
  |> organisation_event()
  |> append_event(conn, organisation, _, previous)
}

/// Every llm provider of the organisation, in order of name.
pub fn providers(conn, organisation) {
  providers.latest(organisation)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}
