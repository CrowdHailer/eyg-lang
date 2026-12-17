import cloud/system/stream
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/list
import mist

type Send {
  Send(BitArray)
  End
}

// A server that answers every request with the chunks, then holds the response open if `hold`.
fn serve(status, chunks, hold) {
  let started = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request: request.Request(mist.Connection)) {
      let assert Ok(_) = mist.read_body(request, 1_000_000)
      case status {
        200 ->
          mist.chunked(
            request,
            response.new(200),
            fn(subject) {
              // Space out the chunks, so they arrive apart from the headers and each other.
              list.index_map(chunks, fn(chunk, i) {
                process.send_after(subject, 20 * { i + 1 }, Send(chunk))
              })
              case hold {
                True -> Nil
                False -> {
                  process.send_after(
                    subject,
                    20 * { list.length(chunks) + 1 },
                    End,
                  )
                  Nil
                }
              }
            },
            fn(state, message, connection) {
              case message {
                Send(chunk) -> {
                  let assert Ok(_) = mist.send_chunk(connection, chunk)
                  mist.ChunkContinue(state)
                }
                End -> mist.ChunkStop
              }
            },
          )
        _ ->
          response.new(status)
          |> response.set_body(mist.Bytes(bytes_tree.from_string("nope")))
      }
    })
    |> mist.bind("localhost")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(started, port) })
    |> mist.start
  let assert Ok(port) = process.receive(started, 1000)
  port
}

fn post(port) {
  request.new()
  |> request.set_method(http.Post)
  |> request.set_scheme(http.Http)
  |> request.set_host("localhost")
  |> request.set_port(port)
  |> request.set_path("/api/chat")
  |> request.set_header("content-type", "application/json")
  |> request.set_body(<<"{}">>)
}

pub fn read_the_chunks_of_a_response_as_they_arrive_test() {
  let port = serve(200, [<<"one">>, <<"two">>, <<"three">>], False)
  let assert Ok(response) = stream.send(post(port), 1000)
  let assert Ok(body) =
    stream.fold(response, <<>>, fn(body, chunk) { <<body:bits, chunk:bits>> })
  assert <<"onetwothree">> == body
}

pub fn a_response_that_is_not_ok_is_read_whole_test() {
  let port = serve(401, [], False)
  assert Error(stream.Status(401, <<"nope">>)) == stream.send(post(port), 1000)
}

pub fn a_response_that_stops_arriving_times_out_test() {
  let port = serve(200, [<<"one">>], True)
  let assert Ok(response) = stream.send(post(port), 200)
  // A chunk is read before the response finishes.
  assert Ok(stream.Chunk(<<"one">>)) == stream.next(response)
  assert Error(stream.Timeout) == stream.next(response)
}

pub fn a_server_that_is_not_there_fails_test() {
  // Nothing listens on port 1.
  let assert Error(stream.Failed(_)) = stream.send(post(1), 1000)
}
