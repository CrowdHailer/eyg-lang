import cloud/storage/data/auth_sessions
import cloud/storage/data/chats
import cloud/storage/data/members
import cloud/storage/data/organisations
import cloud/storage/data/terminals
import cloud/storage/data/users
import gleam/dynamic
import gleam/dynamic/decode
import gleam/http/response.{type Response}
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import multiformats/cid/v1
import overlay/llm/chat
import overlay/llm/tool
import pog
import youid/uuid

// This should porentially be split into box.Event and member.Event (or org.Event it's not completly clear yet)
pub type Event {
  BoxRenamed(box_id: String, name: String)
  BoxFilesystemUpdated(box_id: String, root: v1.Cid)
  /// The value is sealed, see `storage/vault`.
  SecretSet(name: String, sealed: String)
  SecretDeleted(name: String)
  MemberRoleSet(user_id: String, role: members.Role)
  MemberRemoved(user_id: String)

  // TODO move other events to entity groupings
  // 
  // But we know that storage understands all the tables so the storage domain,
  // or at least storage of organisation domain knows everything that gets stored
  // 
  // Use attached because a terminal can exist outside a box.
  TerminalAttached(terminal_id: String, box_id: String)
  // TODO should box_id and base be combined into a pointer?
  CodeSubmitted(terminal_id: String, base: Int, code: String)
  // TODO what was committed Execution/Changes/Outcome
  // Is action or next better
  // root is the file system after execution
  // merged is the box revision after merging, saved as a single transaction
  // TODO add transaction id to data or providence to file changes
  CheckpointCommitted(
    terminal_id: String,
    root: v1.Cid,
    merged: Int,
    next: terminals.Next,
  )
  /// The files the code left conflict with the box at revision `head`, or are not valid.
  CheckpointRejected(
    terminal_id: String,
    root: v1.Cid,
    head: Int,
    reason: String,
    next: terminals.Next,
  )
  /// The response to the request the code made, or why there is none.
  /// The code continues against the files of the box at revision `base`.
  TerminalResumed(
    terminal_id: String,
    base: Int,
    response: Result(Response(BitArray), String),
  )
  /// The code stopped before it finished, such as while it waited for a response.
  TerminalHalted(terminal_id: String)
  /// The variables of earlier code are cleared, code sent after this starts without them.
  TerminalCleared(terminal_id: String)
  // The events of a chat, see `cloud/storage/data/chats`.
  /// The first message for the llm, which starts a chat about a box.
  ChatStarted(chat_id: String, box_id: String, llm: String, message: String)
  /// A message for the llm.
  MessageSent(chat_id: String, message: String)
  /// The llm's completion, recorded as soon as it is received. Its tool calls run next.
  CompletionReceived(chat_id: String, completion: chat.Completion(tool.Call))
  /// What a tool call came to, as the llm is told it.
  ToolCallReturned(
    chat_id: String,
    call: String,
    result: Result(String, String),
  )
  /// The llm could not be asked, the turn ends and the llm is told why on the next turn.
  CompletionFailed(chat_id: String, reason: String)
  /// The turn was stopped. Tool calls that had not returned are recorded as cancelled before it.
  ChatCancelled(chat_id: String)
  /// A schedule of a box was seen in its configuration, it runs next at `next_run`, in seconds since the Unix epoch.
  ScheduleAdded(box_id: String, name: String, cron: String, next_run: Int)
  /// A run of the schedule is claimed by moving its next run forward.
  ScheduleClaimed(box_id: String, name: String, cron: String, next_run: Int)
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
    SecretSet(name:, sealed:) -> #(
      "secrets",
      organisation,
      "set",
      json.object([
        #("name", json.string(name)),
        #("sealed", json.string(sealed)),
      ]),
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
    TerminalAttached(terminal_id:, box_id:) -> #(
      "terminal",
      terminal_id,
      "attached",
      json.object([#("box_id", json.string(box_id))]),
    )
    CodeSubmitted(terminal_id:, base:, code:) -> #(
      "terminal",
      terminal_id,
      "code_submitted",
      json.object([#("base", json.int(base)), #("code", json.string(code))]),
    )
    CheckpointCommitted(terminal_id:, root:, merged:, next:) -> #(
      "terminal",
      terminal_id,
      "checkpoint_committed",
      json.object([
        #("merged", json.int(merged)),
        #("root", json.string(v1.to_string(root))),
        #("next", terminals.next_to_json(next)),
      ]),
    )
    CheckpointRejected(terminal_id:, root:, head:, reason:, next:) -> #(
      "terminal",
      terminal_id,
      "checkpoint_rejected",
      json.object([
        #("head", json.int(head)),
        #("root", json.string(v1.to_string(root))),
        #("reason", json.string(reason)),
        #("next", terminals.next_to_json(next)),
      ]),
    )
    TerminalResumed(terminal_id:, base:, response:) -> #(
      "terminal",
      terminal_id,
      "resumed",
      json.object([
        #("base", json.int(base)),
        case response {
          Ok(response) -> #("response", terminals.response_json(response))
          Error(reason) -> #("error", json.string(reason))
        },
      ]),
    )
    TerminalHalted(terminal_id:) -> #(
      "terminal",
      terminal_id,
      "halted",
      json.object([]),
    )
    TerminalCleared(terminal_id:) -> #(
      "terminal",
      terminal_id,
      "cleared",
      json.object([]),
    )
    ScheduleAdded(box_id:, name:, cron:, next_run:) -> #(
      "schedule",
      schedule_id(box_id, name),
      "added",
      schedule_json(cron, next_run),
    )
    ScheduleClaimed(box_id:, name:, cron:, next_run:) -> #(
      "schedule",
      schedule_id(box_id, name),
      "claimed",
      schedule_json(cron, next_run),
    )
    ChatStarted(chat_id:, box_id:, llm:, message:) -> #(
      "chat",
      chat_id,
      "started",
      json.object([
        #("box_id", json.string(box_id)),
        #("llm", json.string(llm)),
        #("message", json.string(message)),
      ]),
    )
    MessageSent(chat_id:, message:) -> #(
      "chat",
      chat_id,
      "sent",
      json.object([#("message", json.string(message))]),
    )
    CompletionReceived(chat_id:, completion:) -> #(
      "chat",
      chat_id,
      "replied",
      json.object([#("completion", chats.completion_to_json(completion))]),
    )
    ToolCallReturned(chat_id:, call:, result:) -> #(
      "chat",
      chat_id,
      "returned",
      json.object([
        #("call", json.string(call)),
        case result {
          Ok(text) -> #("value", json.string(text))
          Error(reason) -> #("error", json.string(reason))
        },
      ]),
    )
    CompletionFailed(chat_id:, reason:) -> #(
      "chat",
      chat_id,
      "failed",
      json.object([#("reason", json.string(reason))]),
    )
    ChatCancelled(chat_id:) -> #("chat", chat_id, "cancelled", json.object([]))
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
pub fn append_event(conn, organisation, event, previous) {
  insert_event(event, previous, organisation)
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
  append_event(conn, organisation, BoxRenamed(box_id:, name:), previous)
  |> result.replace(box_id)
}

// TODO move this, and box queries, to a box module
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

pub type Revision {
  Revision(seq: Int, root: String)
}

fn revision_decoder() -> decode.Decoder(Revision) {
  use seq <- decode.field(0, decode.int)
  use root <- decode.field(1, decode.string)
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

pub fn box_registry_version(conn, organisation) {
  "SELECT max(seq) FROM organisation_events
WHERE organisation = $1 AND entity_type = 'box_registry' AND entity_id = $1"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning(decode.field(0, decode.optional(decode.int), decode.success))
  |> pog.execute(conn)
  |> result.try(expected)
}

pub fn box_terminals(conn, organisation, box_id) {
  terminals.for_box(organisation, box_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The named boxes of every organisation.
pub fn all_named_boxes(conn) {
  "SELECT organisation, id, name, seq, root
FROM current_boxes
WHERE name IS NOT NULL"
  |> pog.query
  |> pog.returning(box_decoder())
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The organisation of a box, for a box known by its id alone, such as for an artifact.
pub fn box_organisation(conn, box_id) {
  "SELECT organisation FROM current_boxes WHERE id = $1"
  |> pog.query
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(decode.field(0, decode.string, decode.success))
  |> pog.execute(conn)
  |> result.try(single)
}

/// A schedule of a box is an entity of its own, its id is the box and the schedule's name.
pub fn schedule_id(box_id: String, name: String) -> String {
  box_id <> "/" <> name
}

fn schedule_json(cron, next_run) {
  json.object([#("cron", json.string(cron)), #("next_run", json.int(next_run))])
}

/// A schedule after its event `seq`, the next run is in seconds since the Unix epoch.
pub type Schedule {
  Schedule(cron: String, next_run: Int, seq: Int)
}

pub fn get_schedule(conn, organisation, box_id, name) {
  "SELECT payload->>'cron', (payload->>'next_run')::BIGINT, seq
FROM organisation_events
WHERE organisation = $1 AND entity_type = 'schedule' AND entity_id = $2
ORDER BY seq DESC LIMIT 1"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(schedule_id(box_id, name)))
  |> pog.returning({
    use cron <- decode.field(0, decode.string)
    use next_run <- decode.field(1, decode.int)
    use seq <- decode.field(2, decode.int)
    decode.success(Schedule(cron:, next_run:, seq:))
  })
  |> pog.execute(conn)
  |> result.try(single)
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

pub fn chat_timeline(conn, organisation, chat_id) {
  chats.timeline(organisation, chat_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn terminal_timeline(conn, organisation, terminal_id) {
  terminals.timeline(organisation, terminal_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

pub fn terminal_history(conn, organisation, terminal_id) {
  terminals.history(organisation, terminal_id)
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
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

/// previous is optional so a new unnamed box can be created by updating the file system.
pub fn update_filesystem(conn, organisation, box_id, previous, new) {
  append_event(
    conn,
    organisation,
    BoxFilesystemUpdated(box_id:, root: new),
    previous,
  )
}

/// Update the files of a box and record the event that follows from the new revision, in one transaction.
/// `then` is given the sequence of the revision and returns the event with the sequence it follows.
/// Returns the rows of the revision and the event, either both are recorded or neither.
pub fn update_filesystem_then(conn, organisation, box_id, previous, new, then) {
  pog.transaction(conn, fn(conn) {
    use revision <- result.try(update_filesystem(
      conn,
      organisation,
      box_id,
      previous,
      new,
    ))
    let #(event, previous) = then(revision.seq)
    append_event(conn, organisation, event, previous)
    |> result.map(fn(row) { #(revision, row) })
  })
  |> result.map_error(fn(error) {
    case error {
      pog.TransactionQueryError(error) -> error
      pog.TransactionRolledBack(error) -> error
    }
  })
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

/// Add a secret to the organisation, or replace the secret with the same name.
/// A sealed value stays in the event that set it, deleting a secret only stops it being read.
pub fn set_secret(conn, organisation, name, sealed) {
  append_after_latest(conn, organisation, SecretSet(name:, sealed:))
}

pub fn delete_secret(conn, organisation, name) {
  append_after_latest(conn, organisation, SecretDeleted(name:))
}

/// Every secret of the organisation with its sealed value, in order of name.
pub fn secrets(conn, organisation) {
  "SELECT name, sealed FROM (
  SELECT DISTINCT ON (payload->>'name') payload->>'name' AS name, kind, payload->>'sealed' AS sealed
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
    use sealed <- decode.field(1, decode.string)
    decode.success(#(name, sealed))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}
