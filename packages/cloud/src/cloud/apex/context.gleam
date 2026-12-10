import cloud/assistance
import cloud/assistance/live
import cloud/compute/terminal
import cloud/config
import cloud/storage
import cloud/storage/vault
import gleam/dict.{type Dict}
import gleam/option.{None, Some}
import ogre/origin
import overlay/llm/provider
import pog

pub type Context {
  Context(
    secret_key_base: String,
    conn: pog.Connection,
    bucket: config.S3Bucket,
    hub: origin.Origin,
    // The workers of the terminals in use.
    terminals: terminal.Terminals,
    // The llms a chat can be with, by name, the chats of every organisation can use them.
    llms: Dict(String, provider.Llm),
    // The completions arriving in chats now.
    live: live.Live,
  )
}

/// Chats can be with the configured llm, if there is one, by the name of its model.
pub fn from_config(config, conn, terminals, live) {
  let config.Config(secret_key_base:, bucket:, hub:, llm:, ..) = config
  let llms = case llm {
    Some(llm) -> dict.from_list([#(llm.model, llm)])
    None -> dict.new()
  }
  Context(secret_key_base:, conn:, bucket:, hub:, terminals:, llms:, live:)
}

/// The events and blocks of one organisation.
pub fn storage(context: Context, organisation: String) -> storage.Context {
  let vault = vault.key(context.secret_key_base)
  storage.new(context.conn, organisation, context.bucket, vault)
}

/// Assistance in one organisation.
pub fn assistance(
  context: Context,
  organisation: String,
) -> assistance.Context {
  let Context(hub:, terminals:, llms:, live:, ..) = context
  let storage = storage(context, organisation)
  assistance.Context(storage:, hub:, terminals:, llms:, live:)
}
