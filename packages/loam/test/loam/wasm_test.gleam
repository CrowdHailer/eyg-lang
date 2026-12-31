import gleam/bit_array
import gleam/javascript/promise
import gleam/list
import loam/wasm
import simplifile
import touch_grass/wasm_call.{Input}

fn call(function, input) {
  let assert Ok(module) = simplifile.read_bits("test/fixtures/calls.wasm")
  wasm.call(Input(module:, function:, input:), 5000)
}

pub fn bytes_are_passed_and_returned_test() {
  use output <- promise.await(call("echo", <<0, 255, 1>>))
  assert output == Ok(<<0, 255, 1>>)
  use output <- promise.map(call("echo", <<>>))
  assert output == Ok(<<>>)
}

pub fn input_can_be_a_slice_test() {
  let assert <<_:size(3), input:bytes-size(2), _:bits>> = <<1:3, "ab", 0:5>>
  use output <- promise.map(call("echo", input))
  assert output == Ok(<<"ab">>)
}

pub fn memory_can_grow_for_the_input_test() {
  let input = bit_array.concat(list.repeat(<<"0123456789">>, 20_000))
  use output <- promise.map(call("echo", input))
  assert output == Ok(input)
}

pub fn state_is_not_kept_between_calls_test() {
  use first <- promise.await(call("count", <<>>))
  use second <- promise.map(call("count", <<>>))
  assert first == Ok(<<1>>)
  assert second == Ok(<<1>>)
}

pub fn failed_calls_are_errors_test() {
  use trapped <- promise.await(call("trap", <<>>))
  assert trapped == Error("trap trapped")
  use outside <- promise.await(call("outside", <<>>))
  assert outside == Error("outside returned output outside of its memory")
  use number <- promise.await(call("number", <<>>))
  assert number == Error("number did not return an i64")
  use missing <- promise.map(call("missing", <<>>))
  assert missing == Error("module does not export the function missing")
}

pub fn a_call_that_does_not_return_is_stopped_test() {
  let assert Ok(module) = simplifile.read_bits("test/fixtures/calls.wasm")
  use output <- promise.map(wasm.call(Input(module, "spin", <<>>), 200))
  assert output == Error("spin did not finish in 200ms")
}

pub fn invalid_module_test() {
  use output <- promise.map(wasm.call(Input(<<"text">>, "echo", <<>>), 5000))
  assert output == Error("invalid WebAssembly module")
}

pub fn imports_are_rejected_test() {
  // (module (import "env" "now" (func)))
  let module = <<
    0, "asm", 1:little-32, 1, 4, 1, 0x60, 0, 0, 2, 11, 1, 3, "env", 3, "now", 0,
    0,
  >>
  use output <- promise.map(wasm.call(Input(module, "echo", <<>>), 5000))
  assert output == Error("module must not have imports, found env.now")
}
