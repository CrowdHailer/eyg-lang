import cloud/compute/terminal
import cloud/config
import cloud/storage
import cloud/storage/vault
import ogre/origin
import pog

pub type Context {
  Context(
    secret_key_base: String,
    conn: pog.Connection,
    bucket: config.S3Bucket,
    hub: origin.Origin,
    // The workers of the terminals in use.
    terminals: terminal.Terminals,
  )
}

pub fn from_config(config, conn, terminals) {
  let config.Config(secret_key_base:, bucket:, hub:, ..) = config
  Context(secret_key_base:, conn:, bucket:, hub:, terminals:)
}

/// The events and blocks of one organisation.
pub fn storage(context: Context, organisation: String) -> storage.Context {
  let vault = vault.key(context.secret_key_base)
  storage.new(context.conn, organisation, context.bucket, vault)
}
