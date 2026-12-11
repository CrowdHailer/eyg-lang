//// A local hub where a package has one release, version 1 of the module.

import cloud/system
import eyg/ir/cid
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import midas/effect
import mist
import multiformats/cid/v1
import ogre/origin

pub fn start(
  package: String,
  module: ir.Node(Nil),
) -> #(origin.Origin, v1.Cid) {
  let module_cid =
    cid.from_tree(module, system.hash(effect.Sha256, _))(fn(cid) { cid })
  let started = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request: request.Request(mist.Connection)) {
      let body = case request.path {
        "/packages/pull" -> {
          let query = request.get_query(request)
          let entries = case query {
            Ok(query) ->
              case list.key_find(query, "since") {
                Ok("0") | Error(Nil) -> [release(package, module_cid)]
                Ok(_) -> []
              }
            Error(Nil) -> [release(package, module_cid)]
          }
          json.object([#("entries", json.preprocessed_array(entries))])
          |> json.to_string
          |> bytes_tree.from_string
        }
        _ -> bytes_tree.from_bit_array(dag_json.to_block(module))
      }
      response.new(200) |> response.set_body(mist.Bytes(body))
    })
    |> mist.bind("localhost")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(started, port) })
    |> mist.start
  let assert Ok(port) = process.receive(started, 1000)
  let assert Ok(origin) =
    origin.from_string_strict("http://localhost:" <> int.to_string(port))
  #(origin, module_cid)
}

// The hub's entry for the first release of the package.
fn release(package, module) {
  let payload =
    json.object([
      #("sequence", json.int(1)),
      #("previous", json.null()),
      #("signatory", cid_json(module)),
      #("key", json.string("key")),
      #("type", json.string("release")),
      #(
        "content",
        json.object([
          #("package", json.string(package)),
          #("version", json.int(1)),
          #("module", cid_json(module)),
        ]),
      ),
    ])
  json.object([
    #("cursor", json.int(1)),
    #("cid", cid_json(module)),
    #("payload", json.string(json.to_string(payload))),
    #("entity", cid_json(module)),
    #("sequence", json.int(1)),
    #("type", json.string("release")),
  ])
}

fn cid_json(cid) {
  json.object([#("/", json.string(v1.to_string(cid)))])
}
