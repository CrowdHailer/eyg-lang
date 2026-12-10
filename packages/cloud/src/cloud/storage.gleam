import cloud/config
import cloud/storage/blobs
import cloud/storage/data
import cloud/storage/vault
import gleam/list
import gleam/result
import pog

/// Secrets are sealed by the vault before they are stored.
pub type Context {
  Context(
    conn: pog.Connection,
    organisation: String,
    blobs: blobs.Store,
    vault: vault.Key,
  )
}

pub fn new(
  conn: pog.Connection,
  organisation: String,
  bucket: config.S3Bucket,
  vault: vault.Key,
) -> Context {
  Context(conn:, organisation:, blobs: blobs.new(bucket, organisation), vault:)
}

pub fn run(context: Context, effect) {
  blobs.run(context.blobs, effect)
}

pub fn list_boxes(context: Context) {
  data.list_boxes(context.conn, context.organisation)
}

pub fn get_box(context: Context, box_id) {
  data.get_box(context.conn, context.organisation, box_id)
}

pub fn get_box_revisions(context: Context, box_id) {
  data.get_box_revisions(context.conn, context.organisation, box_id)
}

pub fn get_box_revision(context: Context, box_id, seq) {
  data.get_box_revision(context.conn, context.organisation, box_id, seq)
}

pub fn create_box(context: Context, name, previous) {
  data.create_box(context.conn, context.organisation, name, previous)
}

pub fn box_registry_version(context: Context) {
  data.box_registry_version(context.conn, context.organisation)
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

pub fn update_filesystem_then(context: Context, box_id, previous, root, then) {
  data.update_filesystem_then(
    context.conn,
    context.organisation,
    box_id,
    previous,
    root,
    then,
  )
}

pub fn box_terminals(context: Context, box_id) {
  data.box_terminals(context.conn, context.organisation, box_id)
}

pub fn get_schedule(context: Context, box_id, name) {
  data.get_schedule(context.conn, context.organisation, box_id, name)
}

pub fn box_chats(context: Context, box_id) {
  data.box_chats(context.conn, context.organisation, box_id)
}

pub fn chat_history(context: Context, chat_id) {
  data.chat_history(context.conn, context.organisation, chat_id)
}

pub fn chat_timeline(context: Context, chat_id) {
  data.chat_timeline(context.conn, context.organisation, chat_id)
}

pub fn terminal_timeline(context: Context, terminal_id) {
  data.terminal_timeline(context.conn, context.organisation, terminal_id)
}

pub fn terminal_history(context: Context, terminal_id) {
  data.terminal_history(context.conn, context.organisation, terminal_id)
}

pub fn append_event(context: Context, event, previous) {
  data.append_event(context.conn, context.organisation, event, previous)
}

pub fn set_secret(context: Context, name, value) {
  let sealed = vault.seal(context.vault, value, for: secret(context, name))
  data.set_secret(context.conn, context.organisation, name, sealed)
}

pub fn delete_secret(context: Context, name) {
  data.delete_secret(context.conn, context.organisation, name)
}

/// Every secret of the organisation, its value is an error if it was sealed with another key.
pub fn secrets(context: Context) {
  use secrets <- result.map(data.secrets(context.conn, context.organisation))
  list.map(secrets, fn(row) {
    let #(name, sealed) = row
    #(name, vault.open(context.vault, sealed, for: secret(context, name)))
  })
}

// A secret is sealed for its organisation and name.
fn secret(context: Context, name) {
  context.organisation <> "/secrets/" <> name
}
