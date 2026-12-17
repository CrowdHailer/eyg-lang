//// Make a request and read the body of its response as it arrives, with httpc.
//// The process that sends the request reads the response, see `notes/streaming-with-httpc.md`.

import cloud/system
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process
import gleam/http/request
import gleam/httpc
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import midas/effect

pub type Error {
  /// The response was not OK, it is not streamed.
  Status(status: Int, headers: List(#(String, String)), body: BitArray)
  Failed(reason: effect.FetchError)
  /// The next part of the response did not arrive in time.
  TimedOut
}

// httpc's timeout is for the whole response, the reader gives up sooner.
const longest = 3_600_000

/// Send the request and fold over each part of the body as it arrives, until `f` stops.
/// Each part, the first after sending the request, must arrive within `idle` milliseconds.
pub fn fold(
  request: request.Request(BitArray),
  idle: Int,
  state: a,
  f: fn(a, BitArray) -> list.ContinueOrStop(a),
) -> Result(a, Error) {
  let config = httpc.configure() |> httpc.timeout(longest)
  use id <- result.try(
    httpc.dispatch_stream_bits(config, request)
    |> result.map_error(fn(reason) { Failed(system.fetch_error(reason)) }),
  )
  cancel_when_stopped(id)
  let selector =
    process.new_selector()
    |> process.select_record(atom.create("http"), 1, message)
  receive(selector, idle, None, state, f)
}

// httpc's handler outlives the process reading the response,
// so the request is cancelled when the reader exits, as when a reply is stopped.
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

fn receive(selector, idle, stream: Option(process.Pid), state, f) {
  case process.selector_receive(selector, idle) {
    Ok(Ok(httpc.StreamStart(stream_pid:, ..))) -> {
      httpc.receive_next_stream_message(stream_pid)
      receive(selector, idle, Some(stream_pid), state, f)
    }
    Ok(Ok(httpc.StreamChunk(chunk:, ..))) ->
      case f(state, chunk) {
        list.Continue(state) -> {
          option.map(stream, httpc.receive_next_stream_message)
          receive(selector, idle, stream, state, f)
        }
        list.Stop(state) -> Ok(state)
      }
    Ok(Ok(httpc.StreamEnd(..))) -> Ok(state)
    Ok(Ok(httpc.StreamError(error:, ..))) ->
      Error(Failed(system.fetch_error(error)))
    Ok(Error(reason)) -> Error(reason)
    Error(Nil) -> Error(TimedOut)
  }
}

// httpc only streams an OK response, any other arrives whole as
// `{http, {RequestId, {{Version, Status, Phrase}, Headers, Body}}}`,
// which the fork's stream messages do not cover.
fn message(message: Dynamic) -> Result(httpc.StreamMessage, Error) {
  let whole = {
    use status <- decode.subfield([1, 1, 0, 1], decode.int)
    use headers <- decode.subfield([1, 1, 1], decode.list(header()))
    use body <- decode.subfield([1, 1, 2], decode.bit_array)
    decode.success(Status(status:, headers:, body:))
  }
  case decode.run(message, whole) {
    Ok(status) -> Error(status)
    Error(_) -> Ok(httpc.raw_stream_mapper()(coerce_stream_message(message)))
  }
}

// httpc gives headers as charlists, names in lowercase.
fn header() {
  let charlist =
    decode.list(decode.int)
    |> decode.map(fn(codes) {
      list.filter_map(codes, string.utf_codepoint)
      |> string.from_utf_codepoints
    })
  use name <- decode.field(0, charlist)
  use value <- decode.field(1, charlist)
  decode.success(#(name, value))
}

@external(erlang, "gleam_httpc_ffi", "coerce_stream_message")
fn coerce_stream_message(message: Dynamic) -> httpc.RawStreamMessage
