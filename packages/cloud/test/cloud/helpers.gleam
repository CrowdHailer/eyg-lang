import cloud/access
import cloud/apex/server
import cloud/assistance/context as assistance
import cloud/assistance/live
import cloud/compute
import cloud/compute/execute
import cloud/config
import cloud/identity
import cloud/serial
import cloud/service.{type System, System}
import cloud/storage
import cloud/storage/blobs
import cloud/storage/db/pool
import eyg/hub/cache
import gleam/dict
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Name}
import gleam/http/request
import gleam/int
import howdy/testing
import ogre/origin
import pog
import simplifile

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
  let assert Ok(_) = pool.start(test_pool_name(), postgres)
  // Don't apply migrations automatically as the environment might point to production.
  // let assert Ok(_) = migrations.apply_all(started.data)
  Nil
}

@external(erlang, "cloud_test_ffi", "put")
fn put(key: String, value: String) -> a

@external(erlang, "cloud_test_ffi", "get")
fn get(key: String) -> Result(String, Nil)

/// The pool of the tests' database.
pub fn conn() -> pog.Connection {
  pog.named_connection(test_pool_name())
}

/// A new organisation, each test works in its own so tests do not see each other's boxes.
/// An organisation exists once it has events, so this only makes its id.
pub fn organisation(prefix) {
  unique(prefix)
}

/// The storage of a new organisation, tests use the database through the pool and writes are kept.
pub fn context() -> storage.Context {
  storage.new(conn(), organisation("org"), bucket())
}

/// Compute running in the organisation of the storage, with processes of its own.
pub fn running(context: storage.Context) -> compute.Context {
  service.compute(system(), context.organisation)
}

/// Assistance in a new organisation of a new system, everything a member of the organisation reaches.
pub fn member() -> assistance.Context {
  service.assistance(system(), organisation("org"))
}

/// The system the tests run, each with processes of its own.
pub fn system() -> System {
  let assert Ok(policy) = simplifile.read("policy.eyg")
  let assert Ok(boxes) = serial.start()
  let assert Ok(terminals) = serial.start()
  let assert Ok(chats) = serial.start()
  let assert Ok(live) = live.start()
  System(
    conn: conn(),
    bucket: bucket(),
    boxes: boxes.data,
    terminals: terminals.data,
    chats: chats.data,
    origin: origin.https("eyg.test"),
    cache: cache.ready(),
    policy:,
    llms: dict.new(),
    live:,
  )
}

/// A named box, made after the organisation's latest box names.
pub fn box(context: storage.Context, name: String) -> compute.Box {
  let assert Ok(version) = compute.names_version(context)
  let assert Ok(row) = compute.create_named_box(context, name, version)
  let assert Ok(box) = compute.named_box(context, row)
  box
}

pub fn unique(name) {
  name <> "-" <> int.to_string(int.random(1_000_000_000))
}

/// Blocks are kept in the bucket set by the `S3_` variables, in the part of each organisation.
pub fn bucket() {
  let assert Ok(bucket) = config.bucket()
  let assert True = is_local(bucket.credentials.host)
    as "Cloud tests require the local S3 service (.env.local)"
  bucket
}

/// The state code runs with in the organisation "test".
pub fn state() {
  execute.State(
    origin: origin.https("eyg.test"),
    cache: cache.ready(),
    secrets: dict.new(),
    blobs: blobs.new(bucket(), "test"),
    pins: dict.new(),
  )
}

/// Send a request to the API as a member of the context's organisation, to a service with the member's processes.
/// The path is in the organisation, a member is added to it the first time a request is sent for it.
pub fn dispatch(request: request.Request(_), member: assistance.Context) {
  let organisation = member.compute.storage.organisation
  request.Request(
    ..request,
    path: "/organisations/" <> organisation <> request.path,
  )
  |> request.set_header("authorization", "Bearer " <> token(organisation))
  |> send(member)
}

/// Send a request to the API, to a service with the member's processes.
pub fn send(request, member: assistance.Context) {
  let assistance.Context(compute:, chats:, llms:, live:) = member
  let system =
    System(
      conn: conn(),
      bucket: bucket(),
      boxes: compute.boxes,
      terminals: compute.terminals,
      chats:,
      origin: compute.origin,
      cache: compute.cache,
      policy: compute.policy,
      llms:,
      live:,
    )
  testing.send(request, server.app(system))
}

fn is_local(host: String) -> Bool {
  host == "127.0.0.1" || host == "localhost"
}

/// The token of a member of the organisation, the member is a new user signed up with an email no other test uses.
fn token(organisation) {
  case get(organisation) {
    Ok(token) -> token
    Error(Nil) -> {
      let context = storage.new(conn(), organisation, bucket())
      let email = unique("member") <> "@example.test"
      let password = "Tests-of-the-cloud-1"
      let assert Ok(user) = identity.sign_up(context, email, password)
      let assert Ok(Nil) = access.create_organisation(context, user)
      let assert Ok(session) = identity.sign_in(context, email, password)
      put(organisation, session.session_token)
      session.session_token
    }
  }
}

/// Wait for the check to pass, checking every 10ms.
pub fn wait_until(check: fn() -> Bool, attempts: Int) -> Nil {
  case check(), attempts {
    True, _ -> Nil
    False, 0 -> panic as "timed out waiting"
    False, _ -> {
      process.sleep(10)
      wait_until(check, attempts - 1)
    }
  }
}
