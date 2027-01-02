import eyg/cli/internal/client
import eyg/cli/internal/config
import eyg/cli/internal/roles
import eyg/cli/runtime
import eyg/hub/cache
import eyg/hub/schema
import eyg/ir/car
import eyg/ir/cid
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/bit_array
import gleam/crypto
import gleam/http
import gleam/http/response
import gleam/int
import gleam/json
import gleam/option.{None}
import loam/execute
import loam/os
import loam/sandbox
import loam/system
import midas/continuation
import multiformats/cid/v1
import ogre/origin
import plinthx/node/path
import simplifile

const eyg_origin = origin.Origin(http.Https, "eyg.run", None)

const eyg_client: client.Client = client.Client(origin: eyg_origin)

pub const config: config.Config =
  config.Config(
    client: eyg_client,
    dirs: os.Directories(config_dir: "", cache_dir: "", data_dir: ""),
  )

pub const user = runtime.Context("/", None, system.Local)

pub fn state() {
  execute.State(eyg_origin, cache.empty())
}

@external(javascript, "node:fs", "mkdtempSync")
fn temporary_directory(prefix: String) -> String

pub fn with_config_dir(run) {
  let assert Ok(cwd) = simplifile.current_directory()
  let root = temporary_directory(path.join(cwd, "build/config-"))
  let Nil = run(os.Directories(..config.dirs, config_dir: root))
  let assert Ok(_) = simplifile.delete(root)
  Nil
}

// The CLI discovers role files on disk and reads their contents via Loam.
pub fn with_role(sandbox, file, code) {
  let assert Ok(_) = simplifile.write(file, code)
  sandbox.with_file(sandbox, file, code)
}

pub fn with_roles(run) {
  use dirs <- with_config_dir
  let directory = roles.directory(dirs)
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let assert Ok(policy) =
    simplifile.read("../../eyg_packages/overlay/policy.eyg")
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/project")
    |> with_role(path.join(directory, "broken.eyg"), "{")
    |> with_role(
      path.join(directory, "reader.eyg"),
      "let p = import \"./shared/policy.eyg\"
     {colour: Green({}), policy: p.read_only([\"/library\"])}",
    )
    |> sandbox.with_file(path.join(directory, "shared/policy.eyg"), policy)
  run(dirs, sandbox)
}

pub fn vacant_cid_response() {
  response.new(200)
  |> response.set_body(
    schema.share_response_encode(dag_json.vacant_cid)
    |> json.to_string
    |> bit_array.from_string,
  )
}

pub fn share_server(sandbox: sandbox.Sandbox(_)) {
  sandbox.with_network(
    sandbox,
    fn(request, acc) {
      let assert Ok(archive) = car.decode(request.body)
      let assert [root] = archive.header.roots
      let response =
        response.new(200)
        |> response.set_body(
          schema.share_response_encode(root)
          |> json.to_string
          |> bit_array.from_string,
        )
      #(Ok(response), [request, ..acc])
    },
    [],
  )
}

fn code(i) {
  let source = ir.integer(i)
  // |> ir.map_annotation(fn(_) { [] })
  #(cid_from_tree(source), source)
}

pub fn random_code() {
  code(int.random(1_000_000))
}

fn hash_sha256(bytes) {
  continuation.return(crypto.hash(crypto.Sha256, bytes))
}

pub fn cid_from_tree(source: ir.Node(_)) -> v1.Cid {
  cid.from_tree(source, hash_sha256)(fn(x) { x })
}
