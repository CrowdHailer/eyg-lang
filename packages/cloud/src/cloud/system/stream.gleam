//// Make a request and read the body of its response as it arrives, with httpc.
//// The process that sends the request reads the response, see `notes/streaming-with-httpc.md`.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process
import gleam/http/request
import gleam/httpc
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub type Error {
  /// The response was not OK, it is not streamed.
  Status(status: Int, body: BitArray)
  Failed(reason: String)
}

/// Send the request and fold over each part of the body as it arrives.
/// The whole response must arrive within `timeout` milliseconds.
pub fn fold(
  request: request.Request(BitArray),
  timeout: Int,
  state: a,
  f: fn(a, BitArray) -> a,
) -> Result(a, Error) {
  let config = httpc.configure() |> httpc.timeout(timeout)
  use id <- result.try(
    httpc.dispatch_stream_bits(config, request)
    |> result.map_error(fn(reason) { Failed(string.inspect(reason)) }),
  )
  cancel_when_stopped(id)
  let selector =
    process.new_selector()
    |> process.select_record(atom.create("http"), 1, message)
  receive(selector, None, state, f)
}

// httpc's handler outlives the process reading the response,
// so the request is cancelled when the reader stops, as when a reply is aborted.
fn cancel_when_stopped(id) {
  process.spawn(fn() {
    process.trap_exits(True)
    let _ =
      process.new_selector()
      |> process.select_trapped_exits(fn(_) { Nil })
      |> process.selector_receive_forever
    cancel_request(id)
  })
}

@external(erlang, "httpc", "cancel_request")
fn cancel_request(id: httpc.RequestIdentifier) -> Dynamic

fn receive(selector, stream: Option(process.Pid), state, f) {
  case process.selector_receive_forever(selector) {
    Ok(httpc.StreamStart(stream_pid:, ..)) -> {
      httpc.receive_next_stream_message(stream_pid)
      receive(selector, Some(stream_pid), state, f)
    }
    Ok(httpc.StreamChunk(chunk:, ..)) -> {
      option.map(stream, httpc.receive_next_stream_message)
      receive(selector, stream, f(state, chunk), f)
    }
    Ok(httpc.StreamEnd(..)) -> Ok(state)
    Ok(httpc.StreamError(error:, ..)) -> Error(Failed(string.inspect(error)))
    Error(reason) -> Error(reason)
  }
}

// httpc only streams an OK response, any other arrives whole as
// `{http, {RequestId, {{Version, Status, Phrase}, Headers, Body}}}`,
// which the fork's stream messages do not cover.
fn message(message: Dynamic) -> Result(httpc.StreamMessage, Error) {
  let whole = {
    use status <- decode.subfield([1, 1, 0, 1], decode.int)
    use body <- decode.subfield([1, 1, 2], decode.bit_array)
    decode.success(Status(status:, body:))
  }
  case decode.run(message, whole) {
    Ok(status) -> Error(status)
    Error(_) -> Ok(httpc.raw_stream_mapper()(coerce_stream_message(message)))
  }
}

@external(erlang, "gleam_httpc_ffi", "coerce_stream_message")
fn coerce_stream_message(message: Dynamic) -> httpc.RawStreamMessage

pub fn describe(reason: Error) -> String {
  case reason {
    Status(status:, ..) -> "The response had status " <> string.inspect(status)
    Failed(reason) -> reason
  }
}
