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

pub fn terminal_history(context: Context, terminal_id) {
  data.terminal_history(context.conn, context.organisation, terminal_id)
}

pub fn append_event(context: Context, event, previous) {
  data.append_event(context.conn, context.organisation, event, previous)
}
