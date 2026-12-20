import cloud/access
import cloud/apex/context
import cloud/apex/router
import cloud/app/config
import cloud/assistance/chat
import cloud/compute
import cloud/compute/box
import cloud/identity
import cloud/storage
import cloud/storage/db/pool
import cloud/storage/vault
import gleam/crypto
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Name}
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/option.{None}
import howdy
import howdy/context as http_context
import howdy/testing
import multiformats/base32
import ogre/operation
import ogre/origin
import pog
import reki
import unixfs/mfs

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

/// The key the tests seal secrets with.
pub fn vault() -> vault.Key {
  vault.key("cloud-tests")
}

fn conn() {
  pog.named_connection(test_pool_name())
}

pub fn context() {
  let assert Ok(bucket) = config.bucket()
  let assert True = is_local(bucket.credentials.host)
    as "Cloud tests require the local S3 service (.env.local)"
  storage.new(conn(), organisation("org"), bucket, vault())
}

pub fn apex_context() {
  let assert Ok(bucket) = config.bucket()
  let assert True = is_local(bucket.credentials.host)
    as "Cloud tests require the local S3 service (.env.local)"
  let terminals = registry()
  context.Context(
    secret_key_base: int.to_string(int.random(1_000_000_000)),
    conn: conn(),
    bucket:,
    hub: hub(),
    terminals:,
    chats: chat.Chats(workers: registry(), terminals:, hub: hub()),
  )
}

pub fn hub() {
  origin.https("eyg.test")
}

fn is_local(host: String) -> Bool {
  host == "127.0.0.1" || host == "localhost"
}

pub fn dispatch(
  operation: operation.Operation(BitArray),
  context: context.Context,
) -> response.Response(BitArray) {
  let app =
    howdy.new()
    |> howdy.controller(router.route(context))

  let req = operation.to_request(operation, origin.https("cloud.eyg.test"))
  let req = request.set_body(req, http_context.fake(req.body, None))

  let res = testing.send(req, app)
  response.set_body(res, testing.bytes(res))
}

pub fn organisation(prefix) {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

/// A user who owns a new organisation, the token of their session and the organisation.
pub fn member(conn: pog.Connection) -> #(String, String) {
  let identity.Session(owner, token) = user(conn)
  let org = organisation("org")
  let assert Ok(Nil) = access.create_organisation(conn, org, owner)
  #(token, org)
}

pub fn user(conn: pog.Connection) {
  let email = email()
  let password = password()
  let assert Ok(#(user_id, encoded_hash)) =
    identity.sign_up(conn, email, password)
  let assert Ok(session) = identity.issue_session(conn, user_id, encoded_hash)
  session
}

pub fn email() {
  base32.encode(crypto.strong_random_bytes(5))
  <> "@"
  <> base32.encode(crypto.strong_random_bytes(5))
}

pub fn password() {
  base32.encode(crypto.strong_random_bytes(15))
}

/// A box policy where every effect passes.
pub const open_policy =
  "let pass = (lift) -> { Pass(lift) }
{append_file: pass, create_key: pass, cwd: pass, delete_file: pass, env: pass, exec: pass, exit: pass, fetch: pass, flip: pass, make_directory: pass, now: pass, random: pass, read_directory: pass, read_file: pass, sleep: pass, standard_error: pass, standard_in: pass, standard_out: pass, write_file: pass}"

/// Write the file to the latest revision of the box.
pub fn write_file(context, box_id, file, contents) {
  let assert Ok(path) = mfs.path(file)
  let assert Ok(_) =
    box.edit_file_latest(
      context,
      hub(),
      box_id,
      compute.write(_, path, <<contents:utf8>>),
    )
  Nil
}

/// A registry of workers, such as terminals or chats.
pub fn registry() {
  let registry = reki.new()
  let assert Ok(_) = reki.start(registry)
  registry
}
