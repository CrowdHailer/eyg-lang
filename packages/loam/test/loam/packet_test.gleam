import gleam/javascript/promise
import loam/internal/process
import touch_grass/exec

pub fn binary_roundtrip_test() {
  use scope <- process.with_scope
  let command = exec.Input("/bin/cat", [], "/", [])
  use result <- promise.map(
    process.with_packets(scope, command, fn(send, receive) {
      use Nil <- promise.try_await(send(<<255, 0, 1, 10>>))
      use Nil <- promise.try_await(send(<<42>>))
      use first <- promise.try_await(receive())
      use second <- promise.try_await(receive())
      promise.resolve(Ok(#(first, second)))
    }),
  )
  assert result == Ok(#(<<255, 0, 1, 10>>, <<42>>))
}

fn read_packet(script) {
  use scope <- process.with_scope
  let command = exec.Input("/bin/sh", ["-c", script], "/", [])
  use _, receive <- process.with_packets(scope, command)
  receive()
}

pub fn partial_packet_test() {
  use result <- promise.map(read_packet(
    "printf '\\0\\0'; sleep 0.03; printf '\\0\\3abc'",
  ))
  assert result == Ok(<<"abc">>)
}

pub fn oversized_packet_test() {
  use result <- promise.map(read_packet("printf '\\377\\377\\377\\377'"))
  assert result == Error("Process packet too large")
}

pub fn incomplete_packet_test() {
  use result <- promise.map(read_packet("printf '\\0\\0\\0\\3ab'"))
  let assert Error(_) = result
}
