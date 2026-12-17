//// Make a request and read the body of its response as it arrives, with hackney.
//// The response is read a part at a time with `next`, any process can read it.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom.{type Atom}
import gleam/http
import gleam/http/request
import gleam/result
import gleam/string
import gleam/uri

/// A request that is being answered, hackney's connection.
pub type Stream

pub type Part {
  Chunk(BitArray)
  Done
}

pub type Error {
  /// The response was not OK, it is not streamed.
  Status(status: Int, body: BitArray)
  Failed(reason: String)
  /// No part arrived in time.
  Timeout
}

type Option {
  RecvTimeout(Int)
}

/// Send the request, waiting up to `timeout` milliseconds for each part of the response.
pub fn send(
  request: request.Request(BitArray),
  timeout: Int,
) -> Result(Stream, Error) {
  let url = request.to_uri(request) |> uri.to_string
  let options = [RecvTimeout(timeout)]
  let streaming = atom.create("stream")
  use stream <- result.try(
    hackney_request(request.method, url, request.headers, streaming, options)
    |> decode.run(ok_with(decode.at([1], decode.dynamic)))
    |> outcome,
  )
  let stream = cast(stream)
  let response = {
    use Nil <- result.try(
      send_body(stream, request.body) |> decode.run(ok()) |> outcome,
    )
    use Nil <- result.try(
      finish_send_body(stream) |> decode.run(ok()) |> outcome,
    )
    use status <- result.try(
      start_response(stream)
      |> decode.run(ok_with(decode.at([1], decode.int)))
      |> outcome,
    )
    case status {
      200 -> Ok(stream)
      status -> {
        let body =
          body(stream)
          |> decode.run(ok_with(decode.at([1], decode.bit_array)))
          |> outcome
          |> result.unwrap(<<>>)
        Error(Status(status:, body:))
      }
    }
  }
  case response {
    Ok(stream) -> Ok(stream)
    Error(reason) -> {
      cancel(stream)
      Error(reason)
    }
  }
}

/// The next part of the response, the stream is closed once it is done or fails.
pub fn next(stream: Stream) -> Result(Part, Error) {
  let chunk = ok_with(decode.at([1], decode.bit_array |> decode.map(Chunk)))
  let done = is_atom("done", Replied(Done))
  let part =
    stream_body(stream)
    |> decode.run(decode.one_of(chunk, [done, failure()]))
    |> outcome
  case part {
    Ok(Chunk(_)) -> part
    _ -> {
      cancel(stream)
      part
    }
  }
}

/// Read every part of the response.
pub fn fold(
  stream: Stream,
  state: a,
  f: fn(a, BitArray) -> a,
) -> Result(a, Error) {
  case next(stream) {
    Ok(Chunk(chunk)) -> fold(stream, f(state, chunk), f)
    Ok(Done) -> Ok(state)
    Error(reason) -> Error(reason)
  }
}

/// Stop the request, no more parts arrive.
pub fn cancel(stream: Stream) -> Nil {
  close(stream)
  Nil
}

pub fn describe(reason: Error) -> String {
  case reason {
    Status(status:, ..) -> "The response had status " <> string.inspect(status)
    Failed(reason) -> reason
    Timeout -> "The response timed out"
  }
}

// hackney returns `ok`, `{ok, ..}` or `{error, Reason}`, the reason is kept to describe it.
type Reply(a) {
  Replied(a)
  Refused(Dynamic)
}

fn outcome(decoded) {
  case decoded {
    Ok(Replied(value)) -> Ok(value)
    Ok(Refused(reason)) ->
      case decode.run(reason, atom.decoder()) {
        Ok(name) ->
          case atom.to_string(name) {
            "timeout" | "recv_timeout" -> Error(Timeout)
            name -> Error(Failed(name))
          }
        Error(_) -> Error(Failed(string.inspect(reason)))
      }
    Error(errors) -> Error(Failed(string.inspect(errors)))
  }
}

fn ok() {
  decode.one_of(is_atom("ok", Replied(Nil)), [failure()])
}

fn ok_with(value) {
  let replied = {
    use tag <- decode.field(0, atom.decoder())
    case atom.to_string(tag) {
      "ok" -> decode.map(value, Replied)
      _ -> decode.failure(Refused(dynamic.nil()), "ok")
    }
  }
  decode.one_of(replied, [failure()])
}

fn failure() {
  use tag <- decode.field(0, atom.decoder())
  use reason <- decode.field(1, decode.dynamic)
  case atom.to_string(tag) {
    "error" -> decode.success(Refused(reason))
    _ -> decode.failure(Refused(reason), "error")
  }
}

fn is_atom(name, value) {
  use found <- decode.then(atom.decoder())
  case atom.to_string(found) == name {
    True -> decode.success(value)
    False -> decode.failure(value, name)
  }
}

@external(erlang, "gleam@function", "identity")
fn cast(connection: Dynamic) -> Stream

@external(erlang, "hackney", "request")
fn hackney_request(
  method: http.Method,
  url: String,
  headers: List(#(String, String)),
  body: Atom,
  options: List(Option),
) -> Dynamic

@external(erlang, "hackney", "send_body")
fn send_body(stream: Stream, body: BitArray) -> Dynamic

@external(erlang, "hackney", "finish_send_body")
fn finish_send_body(stream: Stream) -> Dynamic

@external(erlang, "hackney", "start_response")
fn start_response(stream: Stream) -> Dynamic

@external(erlang, "hackney", "body")
fn body(stream: Stream) -> Dynamic

@external(erlang, "hackney", "stream_body")
fn stream_body(stream: Stream) -> Dynamic

@external(erlang, "hackney", "close")
fn close(stream: Stream) -> Dynamic
