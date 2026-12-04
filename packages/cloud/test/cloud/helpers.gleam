import cloud/compute
import cloud/config
import cloud/db/pool
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Name}
import gleam/int
import pog

@external(erlang, "cloud_ffi", "identity")
fn unsafe_global_name(atom: Atom) -> Name(a)

/// The one place where we assert the message type of this global singleton
fn test_pool_name() -> Name(pog.Message) {
  unsafe_global_name(atom.create("cloud_test_postgres_pool"))
}

pub fn start_db() {
  let assert Ok(postgres) = config.postgres()
  let assert True = is_local(postgres.host)
    as "Cloud tests require the local Postgres service (.env.local)"
  let assert Ok(_started) = pool.start(test_pool_name(), postgres)
  // Don't apply migrations automatically as the environment might point to production.
  // let assert Ok(_) = migrations.apply_all(started.data)
  Nil
}

fn conn() {
  pog.named_connection(test_pool_name())
}

fn organisation(prefix) {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

pub fn context() {
  let assert Ok(bucket) = config.bucket()
  let assert True = is_local(bucket.credentials.host)
    as "Cloud tests require the local S3 service (.env.local)"
  compute.Context(conn: conn(), organisation: organisation("org"), bucket:)
}

fn is_local(host: String) -> Bool {
  host == "127.0.0.1" || host == "localhost"
}
