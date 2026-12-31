import gleam/javascript/promise.{type Promise}
import gleam/result
import touch_grass/exec
import touch_grass/process

pub type Scope

@external(javascript, "./process_ffi.mjs", "withScope")
pub fn with_scope(run: fn(Scope) -> Promise(a)) -> Promise(a)

pub type Mode {
  Pipes
  Capture
  Packets
}

@external(javascript, "./process_ffi.mjs", "start")
fn start(
  scope: Scope,
  command: exec.Input,
  inherit_environment: Bool,
  pipes: List(process.Pipe),
  mode: Mode,
) -> Promise(Result(String, String))

@external(javascript, "./process_ffi.mjs", "wait")
fn wait(scope: Scope, handle: String) -> Promise(Result(exec.Output, String))

/// Exec shares the launcher and scope with Spawn. The foreground child reads
/// the terminal directly and its complete output is collected until EOF.
pub fn exec(scope: Scope, command: exec.Input) {
  use handle <- promise.try_await(start(scope, command, True, [], Capture))
  wait(scope, handle)
}

pub type Send =
  fn(BitArray) -> Promise(Result(Nil, String))

pub type Receive =
  fn() -> Promise(Result(BitArray, String))

/// Private binary channel for a trusted host helper, equivalent to a BEAM
/// port with {packet, 4}. Only complete packet bodies cross this boundary.
pub fn with_packets(
  scope: Scope,
  command: exec.Input,
  run: fn(Send, Receive) -> Promise(Result(a, String)),
) -> Promise(Result(a, String)) {
  use handle <- promise.try_await(start(scope, command, True, [], Packets))
  exchange(scope, handle, run)
}

@external(javascript, "./process_ffi.mjs", "exchange")
fn exchange(
  scope: Scope,
  handle: String,
  run: fn(Send, Receive) -> Promise(Result(a, String)),
) -> Promise(Result(a, String))

/// Keep the helper's private control channel separate from the pipes exposed
/// to the program. Resolve the handle only after the helper signals readiness.
pub type Serve =
  fn(Send, Receive, fn() -> Nil, Receive, fn(Int, BitArray) -> Nil) ->
    Promise(Result(Nil, String))

pub fn spawn_packets(scope: Scope, command: exec.Input, serve: Serve) {
  use handle <- promise.try_await(start(scope, command, False, [], Packets))
  interactive(scope, handle, serve)
}

@external(javascript, "./process_ffi.mjs", "interactive")
fn interactive(
  scope: Scope,
  handle: String,
  serve: Serve,
) -> Promise(Result(String, String))

pub fn perform(scope: Scope, input: process.Request) {
  case input {
    process.Spawn(command, inherit, pipes) -> {
      use handle <- promise.map(start(scope, command, inherit, pipes, Pipes))
      result.map(handle, process.Text)
    }
    _ -> perform_io(scope, input)
  }
}

@external(javascript, "./process_ffi.mjs", "perform")
fn perform_io(
  scope: Scope,
  input: process.Request,
) -> Promise(Result(process.Response, String))

@external(javascript, "./process_ffi.mjs", "close")
pub fn close(scope: Scope) -> Promise(Nil)
