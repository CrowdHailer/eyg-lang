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
