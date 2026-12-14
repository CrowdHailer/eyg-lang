import cloud/compute/terminal
import cloud/config
import ogre/origin
import pog

pub type Context {
  Context(
    secret_key_base: String,
    conn: pog.Connection,
    bucket: config.S3Bucket,
    hub: origin.Origin,
    terminals: terminal.Registry,
  )
}

pub fn from_config(config, conn, terminals) {
  let config.Config(secret_key_base:, bucket:, hub:, ..) = config
  Context(secret_key_base:, conn:, bucket:, hub:, terminals:)
}
