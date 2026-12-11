//// A local web server for code in tests to make requests to, it answers with the path it was sent.
//// A request to `/hold` is answered when the test releases it.

import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/request
import gleam/http/response
import gleam/int
import mist

/// Start a server, it returns the port it listens on.
pub fn start() -> Int {
  holding(process.new_subject())
}

/// Start a server where `arrived` receives a subject to release each request to `/hold`.
pub fn holding(arrived: Subject(Subject(Nil))) -> Int {
  let started = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request: request.Request(mist.Connection)) {
      case request.path {
        "/hold" -> {
          let release = process.new_subject()
          process.send(arrived, release)
          let _ = process.receive(release, 60_000)
          Nil
        }
        _ -> Nil
      }
      response.new(200)
      |> response.set_body(mist.Bytes(bytes_tree.from_string(request.path)))
    })
    |> mist.bind("localhost")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(started, port) })
    |> mist.start
  let assert Ok(port) = process.receive(started, 1000)
  port
}

/// EYG code that gets the path from the server and returns the body of the response.
pub fn get(port: Int, path: String) -> String {
  "match perform Fetch({method: GET({}), scheme: HTTP({}), host: \"localhost\", port: Some("
  <> int.to_string(port)
  <> "), path: \""
  <> path
  <> "\", query: None({}), headers: [], body: !string_to_binary(\"\")}) {
  Ok(response) -> {
    match !string_from_binary(response.body) {
      Ok(body) -> { body }
      Error(_) -> { \"not text\" }
    }
  }
  Error(reason) -> { reason }
}"
}
