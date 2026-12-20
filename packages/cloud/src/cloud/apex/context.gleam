import cloud/app/config
import cloud/assistance/chat
import cloud/compute/ephemeral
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
    terminals: ephemeral.Registry,
    chats: chat.Chats,
  )
}

pub fn from_config(config, conn, terminals, chats) {
  let config.Config(secret_key_base:, bucket:, hub:, ..) = config
  let chats = chat.Chats(workers: chats, terminals:, hub:)
  Context(secret_key_base:, conn:, bucket:, hub:, terminals:, chats:)
}

/// The events and blocks of one organisation.
pub fn storage(context: Context, organisation: String) -> storage.Context {
  let vault = vault.key(context.secret_key_base)
  storage.new(context.conn, organisation, context.bucket, vault)
}
