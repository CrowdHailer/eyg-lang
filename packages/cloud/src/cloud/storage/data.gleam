import cloud/assistance/event as chat_event
import cloud/compute/event as terminal_event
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
  /// A terminal runs code in the box, for a schedule, a chat or a tool call if it has one.
  TerminalStarted(
    terminal_id: String,
    box_id: String,
    schedule: Option(String),
    chat: Option(String),
    call: Option(String),
  )
  TerminalRecorded(terminal_id: String, entry: terminal_event.Entry)
  ScheduleAdded(
    box_id: String,
    name: String,
    cron: String,
    terminal_id: String,
    next_run: Int,
  )
  /// A run of the schedule is claimed by moving its next run forward.
  ScheduleClaimed(
    box_id: String,
    name: String,
    cron: String,
    terminal_id: String,
    next_run: Int,
  )
  ChatStarted(chat_id: String, box_id: String, llm: String)
  ChatRecorded(chat_id: String, entry: chat_event.Entry)
  /// A key from outside the service, such as a Discord channel, has the chat.
  ChatBound(key: String, chat_id: String)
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
    TerminalStarted(terminal_id:, box_id:, schedule:, chat:, call:) -> #(
      "terminal",
      terminal_id,
      "start",
      json.object([
        #("box", json.string(box_id)),
        ..optional([
          #("schedule", schedule),
          #("chat", chat),
          #("call", call),
        ])
      ]),
    )
    TerminalRecorded(terminal_id:, entry:) -> #(
      "terminal",
      terminal_id,
      terminal_event.kind(entry),
      terminal_event.stored(entry),
    )
    ScheduleAdded(box_id:, name:, cron:, terminal_id:, next_run:) -> #(
      "schedule",
      schedule_id(box_id, name),
      "add",
      schedule(cron, terminal_id, next_run),
    )
    ScheduleClaimed(box_id:, name:, cron:, terminal_id:, next_run:) -> #(
      "schedule",
      schedule_id(box_id, name),
      "claim",
      schedule(cron, terminal_id, next_run),
    )
    ChatStarted(chat_id:, box_id:, llm:) -> #(
      "chat",
      chat_id,
      "start",
      json.object([#("box", json.string(box_id)), #("llm", json.string(llm))]),
    )
    ChatRecorded(chat_id:, entry:) -> #(
      "chat",
      chat_id,
      chat_event.kind(entry),
      chat_event.encode(entry),
    )
    ChatBound(key:, chat_id:) -> #(
      "chat_registry",
      organisation,
      "bind",
      json.object([#("key", json.string(key)), #("chat", json.string(chat_id))]),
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

pub fn auth_session_user(conn, token_hash) {
  auth_sessions.user(token_hash)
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

fn optional(fields) {
  case fields {
    [] -> []
    [#(key, Some(value)), ..rest] -> [
      #(key, json.string(value)),
      ..optional(rest)
    ]
    [#(_, None), ..rest] -> optional(rest)
  }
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

/// The organisation of a box, for a box known by its id alone, such as a box set in the configuration.
pub fn box_organisation(conn, box_id) {
  "SELECT organisation FROM current_boxes WHERE id = $1"
  |> pog.query
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(decode.field(0, decode.string, decode.success))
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

/// A terminal runs code in a box. Its first event, `start`, is the box and what it runs code for,
/// the events after it are its journal.
pub type Terminal {
  Terminal(organisation: String, id: String, box: String)
}

// The terminal started by the event `t`, as the columns `terminal_decoder` reads.
const started_terminal = "t.organisation, t.entity_id, t.payload->>'box'"

fn terminal_decoder() -> decode.Decoder(Terminal) {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use box <- decode.field(2, decode.string)
  decode.success(Terminal(organisation:, id:, box:))
}

pub fn get_terminal(conn, organisation, terminal_id) {
  { "SELECT " <> started_terminal <> " FROM organisation_events t
WHERE t.organisation = $1 AND t.entity_type = 'terminal' AND t.entity_id = $2 AND t.kind = 'start'" }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(terminal_id))
  |> pog.returning(terminal_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

/// The terminals of the box, oldest first, those made for a chat are listed with it instead.
pub fn list_terminals(conn, organisation, box_id) {
  { "SELECT " <> started_terminal <> " FROM organisation_events t
WHERE t.organisation = $1 AND t.entity_type = 'terminal' AND t.kind = 'start'
  AND t.payload->>'box' = $2 AND NOT t.payload ? 'chat'
ORDER BY t.seq" }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(terminal_decoder())
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The terminals of a chat, with the tool call each runs if it runs one.
pub fn chat_terminals(conn, organisation, chat_id) {
  {
    "SELECT "
    <> started_terminal
    <> ", t.payload->>'call' FROM organisation_events t
WHERE t.organisation = $1 AND t.entity_type = 'terminal' AND t.kind = 'start' AND t.payload->>'chat' = $2
ORDER BY t.seq"
  }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(chat_id))
  |> pog.returning({
    use terminal <- decode.then(terminal_decoder())
    use call <- decode.field(3, decode.optional(decode.string))
    decode.success(#(terminal, call))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// A terminal as it is listed, with what started it.
pub type ListedTerminal {
  ListedTerminal(
    terminal: Terminal,
    /// The name of its box, an unnamed box has none.
    box: Option(String),
    schedule: Option(String),
    chat: Option(String),
    call: Option(String),
    /// When it was made, in microseconds since the Unix epoch.
    at: Int,
  )
}

/// The most recent terminals in the boxes of the organisation, terminals made for a chat are listed with it instead.
/// Terminals in unnamed boxes are left out unless `unnamed` is true.
pub fn recent_terminals(conn, organisation, limit, unnamed) {
  { "SELECT " <> started_terminal <> ", b.name,
  t.payload->>'schedule', t.payload->>'chat', t.payload->>'call',
  (EXTRACT(EPOCH FROM t.recorded_at) * 1000000)::BIGINT
FROM organisation_events t
LEFT JOIN current_boxes b ON b.organisation = t.organisation AND b.id = t.payload->>'box'
WHERE t.organisation = $3 AND t.entity_type = 'terminal' AND t.kind = 'start' AND NOT t.payload ? 'chat'
  AND ($2 OR b.name IS NOT NULL)
ORDER BY t.seq DESC
LIMIT $1" }
  |> pog.query
  |> pog.parameter(pog.int(limit))
  |> pog.parameter(pog.bool(unnamed))
  |> pog.parameter(pog.text(organisation))
  |> pog.returning({
    use terminal <- decode.then(terminal_decoder())
    use box <- decode.field(3, decode.optional(decode.string))
    use schedule <- decode.field(4, decode.optional(decode.string))
    use chat <- decode.field(5, decode.optional(decode.string))
    use call <- decode.field(6, decode.optional(decode.string))
    use at <- decode.field(7, decode.int)
    decode.success(ListedTerminal(terminal:, box:, schedule:, chat:, call:, at:))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The sequence of the terminal's latest event, the event its journal continues from.
pub fn terminal_version(conn, organisation, terminal_id) {
  version(conn, organisation, "terminal", terminal_id)
}

/// An entry of a terminal's journal as it was recorded.
/// An input has the box event its code starts from, and the root of the box there.
/// A box with no file system events has no root, its files are empty.
pub type JournalEntry {
  JournalEntry(
    /// When it was recorded, in microseconds since the Unix epoch.
    at: Int,
    start: Option(Int),
    root: Option(String),
    entry: String,
  )
}

/// Every entry of the terminal's journal, in order.
pub fn terminal_entries(conn, organisation, terminal_id) {
  "SELECT (EXTRACT(EPOCH FROM j.recorded_at) * 1000000)::BIGINT,
  (j.payload->>'start')::BIGINT,
  (SELECT b.payload->>'root' FROM organisation_events b
    WHERE b.organisation = j.organisation AND b.seq = (j.payload->>'start')::BIGINT),
  j.payload::TEXT
FROM organisation_events j
WHERE j.organisation = $1 AND j.entity_type = 'terminal' AND j.entity_id = $2 AND j.kind <> 'start'
ORDER BY j.seq"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(terminal_id))
  |> pog.returning({
    use at <- decode.field(0, decode.int)
    use start <- decode.field(1, decode.optional(decode.int))
    use root <- decode.field(2, decode.optional(decode.string))
    use entry <- decode.field(3, decode.string)
    decode.success(JournalEntry(at:, start:, root:, entry:))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// A schedule of a box is an entity of its own, its id is the box and the schedule's name.
/// Its events say when it runs next and the terminal it runs in.
pub fn schedule_id(box_id: String, name: String) -> String {
  box_id <> "/" <> name
}

fn schedule(cron, terminal_id, next_run) {
  json.object([
    #("cron", json.string(cron)),
    #("terminal", json.string(terminal_id)),
    #("next_run", json.int(next_run)),
  ])
}

pub type Schedule {
  /// A schedule after its event `seq`, the next run is in seconds since the Unix epoch.
  Schedule(cron: String, terminal: String, next_run: Int, seq: Int)
}

pub fn get_schedule(conn, organisation, box_id, name) {
  "SELECT payload->>'cron', payload->>'terminal', (payload->>'next_run')::BIGINT, seq
FROM organisation_events
WHERE organisation = $1 AND entity_type = 'schedule' AND entity_id = $2
ORDER BY seq DESC LIMIT 1"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(schedule_id(box_id, name)))
  |> pog.returning({
    use cron <- decode.field(0, decode.string)
    use terminal <- decode.field(1, decode.string)
    use next_run <- decode.field(2, decode.int)
    use seq <- decode.field(3, decode.int)
    decode.success(Schedule(cron:, terminal:, next_run:, seq:))
  })
  |> pog.execute(conn)
  |> result.try(single)
}

/// A chat is a conversation with an llm about a box. Its first event, `start`, is the box and the llm,
/// the events after it are its journal. A chat that belongs to something outside the service,
/// such as a Discord channel, is bound to its key in the organisation's chat registry, so a key has one chat.
pub type Chat {
  Chat(organisation: String, id: String, box: String, llm: String)
}

// The chat started by the event `c`, as the columns `chat_decoder` reads.
const started_chat =
  "c.organisation, c.entity_id, c.payload->>'box', c.payload->>'llm'"

fn chat_decoder() -> decode.Decoder(Chat) {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use box <- decode.field(2, decode.string)
  use llm <- decode.field(3, decode.string)
  decode.success(Chat(organisation:, id:, box:, llm:))
}

pub fn get_chat(conn, organisation, chat_id) {
  { "SELECT " <> started_chat <> " FROM organisation_events c
WHERE c.organisation = $1 AND c.entity_type = 'chat' AND c.entity_id = $2 AND c.kind = 'start'" }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(chat_id))
  |> pog.returning(chat_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

/// The chats of the box, oldest first.
pub fn list_chats(conn, organisation, box_id) {
  { "SELECT " <> started_chat <> " FROM organisation_events c
WHERE c.organisation = $1 AND c.entity_type = 'chat' AND c.kind = 'start' AND c.payload->>'box' = $2
ORDER BY c.seq" }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(chat_decoder())
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// A chat as it is listed.
pub type ListedChat {
  ListedChat(
    chat: Chat,
    /// The name of its box, an unnamed box has none.
    box: Option(String),
    /// Whether a channel, such as a Discord thread, made it, rather than a person.
    channel: Bool,
    /// When it was made, in microseconds since the Unix epoch.
    at: Int,
  )
}

/// The most recent chats in the boxes of the organisation.
/// Chats in unnamed boxes are left out unless `unnamed` is true.
pub fn recent_chats(conn, organisation, limit, unnamed) {
  { "SELECT " <> started_chat <> ", b.name,
  EXISTS (
    SELECT 1 FROM organisation_events k
    WHERE k.organisation = c.organisation AND k.entity_type = 'chat_registry' AND k.payload->>'chat' = c.entity_id
  ),
  (EXTRACT(EPOCH FROM c.recorded_at) * 1000000)::BIGINT
FROM organisation_events c
LEFT JOIN current_boxes b ON b.organisation = c.organisation AND b.id = c.payload->>'box'
WHERE c.organisation = $3 AND c.entity_type = 'chat' AND c.kind = 'start'
  AND ($2 OR b.name IS NOT NULL)
ORDER BY c.seq DESC
LIMIT $1" }
  |> pog.query
  |> pog.parameter(pog.int(limit))
  |> pog.parameter(pog.bool(unnamed))
  |> pog.parameter(pog.text(organisation))
  |> pog.returning({
    use chat <- decode.then(chat_decoder())
    use box <- decode.field(4, decode.optional(decode.string))
    use channel <- decode.field(5, decode.bool)
    use at <- decode.field(6, decode.int)
    decode.success(ListedChat(chat:, box:, channel:, at:))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// Every entry of the chat's journal, in order, with when it was recorded in microseconds since the Unix epoch.
pub fn chat_entries(conn, organisation, chat_id) {
  "SELECT (EXTRACT(EPOCH FROM recorded_at) * 1000000)::BIGINT, payload::TEXT
FROM organisation_events
WHERE organisation = $1 AND entity_type = 'chat' AND entity_id = $2 AND kind <> 'start'
ORDER BY seq"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(chat_id))
  |> pog.returning({
    use at <- decode.field(0, decode.int)
    use entry <- decode.field(1, decode.string)
    decode.success(#(at, entry))
  })
  |> pog.execute(conn)
  |> result.map(fn(returned) { returned.rows })
}

/// The sequence of the latest event of the organisation's chat registry, the `previous` a new key is bound after.
pub fn chat_registry_version(conn, organisation) {
  version(conn, organisation, "chat_registry", organisation)
}

/// The chat bound to the key.
pub fn keyed_chat(conn, organisation, key) {
  { "SELECT " <> started_chat <> " FROM organisation_events r
JOIN organisation_events c ON c.organisation = r.organisation AND c.entity_type = 'chat'
  AND c.entity_id = r.payload->>'chat' AND c.kind = 'start'
WHERE r.organisation = $1 AND r.entity_type = 'chat_registry' AND r.entity_id = $1 AND r.payload->>'key' = $2" }
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(key))
  |> pog.returning(chat_decoder())
  |> pog.execute(conn)
  |> result.try(single)
}

/// The box that a `rename` event names, such as the row `create_box` returns.
pub fn renamed_box(row: Row) -> Result(String, Nil) {
  use payload <- result.try(
    decode.run(row.payload, decode.string) |> result.replace_error(Nil),
  )
  json.parse(payload, decode.field("box", decode.string, decode.success))
  |> result.replace_error(Nil)
}
