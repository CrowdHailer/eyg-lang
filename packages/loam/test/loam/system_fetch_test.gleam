import gleam/bit_array
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/javascript/promise.{type Promise}
import gleam/list
import gleam/string
import loam/system
import midas/effect

@external(javascript, "./system_fetch_test_ffi.mjs", "serve")
fn serve(check: fn(Int) -> Promise(a)) -> Promise(a)

@external(javascript, "./system_fetch_test_ffi.mjs", "ownAddress")
fn own_address() -> String

fn fetch(host, port, path, local) {
  request.new()
  |> request.set_scheme(http.Http)
  |> request.set_host(host)
  |> request.set_port(port)
  |> request.set_path(path)
  |> request.set_header("host", "other.test")
  |> request.set_body(<<>>)
  |> system.fetch_once(local)
  |> system.run
}

pub fn one_request_is_made_to_the_host_in_the_url_test() {
  use port <- serve()
  use response <- promise.await(fetch("localhost", port, "/", True))
  let assert Ok(response.Response(status: 200, body:, ..)) = response
  assert bit_array.to_string(body) == Ok("localhost:" <> int.to_string(port))

  use response <- promise.map(fetch("localhost", port, "/redirect", True))
  let assert Ok(response.Response(status: 302, ..)) = response
  Nil
}

pub fn this_computer_and_its_networks_are_not_the_public_internet_test() {
  let own = case string.contains(own_address(), ":") {
    True -> "[" <> own_address() <> "]"
    False -> own_address()
  }
  [
    "localhost", "127.0.0.1", "127.9.9.9", "0.0.0.0", "0x7f000001", "127.1",
    "10.0.0.1", "172.16.0.1", "192.168.1.1", "169.254.169.254",
    "100.100.100.200", "[::1]", "[::]", "[::ffff:127.0.0.1]", "[fe80::1]",
    "[fd00:ec2::254]", "[64:ff9b::7f00:1]", "[2002:7f00:1::]", own,
  ]
  |> list.map(fn(host) {
    use response <- promise.map(fetch(host, 1, "/", False))
    let assert Error(effect.NetworkError(reason)) = response as host
    assert string.contains(reason, "is not on the public internet")
  })
  |> promise.await_list
}
