import cloud/config
import cloud/storage/blobs
import cloud/storage/data
import pog

pub type Context {
  Context(conn: pog.Connection, organisation: String, blobs: blobs.Store)
}

pub fn new(
  conn: pog.Connection,
  organisation: String,
  bucket: config.S3Bucket,
) -> Context {
  Context(conn:, organisation:, blobs: blobs.new(bucket, organisation))
}

pub fn run(context: Context, effect) {
  blobs.run(context.blobs, effect)
}

/// Run `then` in a transaction, an error from it rolls the transaction back.
pub fn transaction(
  context: Context,
  then: fn(Context) -> Result(a, e),
) -> Result(a, pog.TransactionError(e)) {
  pog.transaction(context.conn, fn(conn) { then(Context(..context, conn:)) })
}

pub fn list_boxes(context: Context) {
  data.list_boxes(context.conn, context.organisation)
}

pub fn get_box(context: Context, box_id) {
  data.get_box(context.conn, context.organisation, box_id)
}

pub fn create_box(context: Context, name, previous) {
  data.create_box(context.conn, context.organisation, name, previous)
}

pub fn update_filesystem(context: Context, box_id, previous, root) {
  data.update_filesystem(
    context.conn,
    context.organisation,
    box_id,
    previous,
    root,
  )
}

pub fn append_event(context: Context, event, previous) {
  data.append_event(context.conn, context.organisation, event, previous)
}

pub fn append_after_latest(context: Context, event) {
  data.append_after_latest(context.conn, context.organisation, event)
}

pub fn rename_box(context: Context, box_id, name, previous) {
  data.rename_box(context.conn, context.organisation, box_id, name, previous)
}

pub fn box_registry_version(context: Context) {
  data.box_registry_version(context.conn, context.organisation)
}

pub fn box_names(context: Context) {
  data.box_names(context.conn, context.organisation)
}

pub fn get_box_at(context: Context, box_id, seq) {
  data.get_box_at(context.conn, context.organisation, box_id, seq)
}

pub fn set_secret(context: Context, name, value) {
  data.set_secret(context.conn, context.organisation, name, value)
}

pub fn delete_secret(context: Context, name) {
  data.delete_secret(context.conn, context.organisation, name)
}

pub fn secrets(context: Context) {
  data.secrets(context.conn, context.organisation)
}

pub fn get_terminal(context: Context, terminal_id) {
  data.get_terminal(context.conn, context.organisation, terminal_id)
}

pub fn list_terminals(context: Context, box_id) {
  data.list_terminals(context.conn, context.organisation, box_id)
}

pub fn chat_terminals(context: Context, chat_id) {
  data.chat_terminals(context.conn, context.organisation, chat_id)
}

pub fn recent_terminals(context: Context, limit, unnamed) {
  data.recent_terminals(context.conn, context.organisation, limit, unnamed)
}

pub fn terminal_version(context: Context, terminal_id) {
  data.terminal_version(context.conn, context.organisation, terminal_id)
}

pub fn terminal_entries(context: Context, terminal_id) {
  data.terminal_entries(context.conn, context.organisation, terminal_id)
}

pub fn get_schedule(context: Context, box_id, name) {
  data.get_schedule(context.conn, context.organisation, box_id, name)
}

pub fn get_chat(context: Context, chat_id) {
  data.get_chat(context.conn, context.organisation, chat_id)
}

pub fn list_chats(context: Context, box_id) {
  data.list_chats(context.conn, context.organisation, box_id)
}

pub fn recent_chats(context: Context, limit, unnamed) {
  data.recent_chats(context.conn, context.organisation, limit, unnamed)
}

pub fn chat_entries(context: Context, chat_id) {
  data.chat_entries(context.conn, context.organisation, chat_id)
}

pub fn chat_registry_version(context: Context) {
  data.chat_registry_version(context.conn, context.organisation)
}

pub fn keyed_chat(context: Context, key) {
  data.keyed_chat(context.conn, context.organisation, key)
}

/// The named boxes of every organisation, with the organisation each is in.
pub fn all_named_boxes(conn: pog.Connection) {
  data.all_named_boxes(conn)
}

/// The organisation a box is in, found from the box's id alone.
pub fn box_organisation(conn: pog.Connection, box_id) {
  data.box_organisation(conn, box_id)
}
