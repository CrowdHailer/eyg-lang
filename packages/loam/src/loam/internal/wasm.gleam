//// One synchronous invocation.

import envoy
import gleam/bit_array
import gleam/bool
import gleam/list
import gleam/result
import gleam/string
import touch_grass/exec
import touch_grass/wasi_exec

// The runner retains 8 MiB per stream, plus a four-byte guest exit code.
const max_buffer = 16_777_220

const timeout_ms = 600_000

pub fn run(input: wasi_exec.Input) -> Result(wasi_exec.Output, String) {
  let args = [input.directory, ..input.arguments]
  use <- bool.guard(
    list.any(args, string.contains(_, "\u{0}")),
    Error("arguments cannot contain NUL"),
  )
  let size = bit_array.byte_size(input.module)
  use <- bool.guard(size > 33_554_432, Error("Module exceeds 32 MiB"))
  use <- bool.guard(
    bit_array.byte_size(input.stdin) > 67_108_864,
    Error("WASI stdin exceeds 64 MiB"),
  )
  let program = envoy.get("EYG_WASI_RUN") |> result.unwrap("eyg-wasi-run")
  let command = exec.Input(program, args, "/", [])
  let request = <<size:32, input.module:bits, input.stdin:bits>>
  use #(status, output, stderr) <- result.try(run_binary(
    command,
    request,
    max_buffer,
    timeout_ms,
  ))
  case status, output {
    0, <<exit:signed-size(32), stdout:bits>> ->
      Ok(wasi_exec.Output(exit, stdout, stderr))
    0, _ -> Error("Missing WASI exit status")
    _, _ ->
      case bit_array.to_string(stderr) {
        Ok(reason) if reason != "" -> Error(string.trim_end(reason))
        _ -> Error("eyg-wasi-run failed")
      }
  }
}

/// Private helpers take binary input and keep the two output streams separate.
@external(javascript, "./wasm_ffi.mjs", "runBinary")
pub fn run_binary(
  input: exec.Input,
  stdin: BitArray,
  max_buffer: Int,
  timeout_ms: Int,
) -> Result(#(Int, BitArray, BitArray), String)
