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
  compute.Context(conn: conn(), organisation: organisation("org"))
}
