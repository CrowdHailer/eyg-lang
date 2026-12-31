//// A scope for trusted resources. The first display request allocates Xvfb.
//// Screen uses the same line protocol and X11 coordinates as the CLI.

import cloud/box/browser.{type Value}
import cloud/storage/blobs
import cloud/wasm
import envoy
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/result
import touch_grass/process
import touch_grass/screen
import touch_grass/wasi_exec
import unixfs/mfs

pub type Session

@external(erlang, "cloud_session_ffi", "start")
pub fn start() -> Session

@external(erlang, "cloud_session_ffi", "start_box")
pub fn start_box(organisation: String, box: String) -> Session

@external(erlang, "cloud_session_ffi", "close")
pub fn close(session: Session) -> Nil

@external(erlang, "cloud_session_ffi", "screen")
fn exchange(session: Session, line: String) -> Result(String, String)

pub fn screen(session, command) {
  use line <- result.try(screen.request(command))
  use reply <- result.try(exchange(session, line))
  screen.reply(command, reply)
}

pub type Request {
  Browser(Value)
  Screen(screen.Command)
  SpawnWasm(blobs.Store, mfs.Entry, wasi_exec.Input, wasm.Check, window: Bool)
  Process(process.Request)
}

@external(erlang, "cloud_session_ffi", "spawn_guest")
fn spawn_guest(
  session: Session,
  executable: String,
  args: List(String),
  module: BitArray,
  window: Bool,
  respond: fn(BitArray) -> Result(#(BitArray, wasm.Access), String),
) -> Result(process.Response, String)

@external(erlang, "cloud_session_ffi", "io")
fn io(
  session: Session,
  id: String,
  action: process.Request,
) -> Result(process.Response, String)

@external(erlang, "cloud_session_ffi", "browser")
fn browser(session: Session, command: Value) -> Result(Value, String)

@external(erlang, "cloud_session_ffi", "with_session")
fn scoped(run: fn(Session) -> a) -> a

pub fn with_session(run: fn(fn(Request) -> Result(Value, String)) -> a) -> a {
  use session <- scoped
  run(send(session, _))
}

pub fn send(session, request) {
  case request {
    SpawnWasm(store, root, input, check, window) -> {
      let response = {
        use #(program, args, respond) <- result.try(wasm.interactive(
          store,
          root,
          input,
          check,
        ))
        spawn_guest(session, program, args, input.module, window, respond)
      }
      Ok(process.encode(response))
    }
    Process(action) -> {
      case action {
        process.Read(id, ..) | process.Write(id, ..) | process.Stop(id) ->
          Ok(process.encode(io(session, id, action)))
        _ -> Error("Only WASI process handles are available")
      }
    }
    Browser(command) -> browser(session, command)
    Screen(command) -> Ok(screen.encode(screen(session, command)))
  }
}

/// Offline release smoke check, including the EYG driver and PNG decoder.
pub fn check() {
  use send <- with_session
  let assert Ok(v.Tagged("Ok", page)) =
    send(Browser(v.Tagged("Screenshot", v.unit())))
  let assert Ok(file) = cast.field("file", cast.any, page)
  let assert Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bits>>) =
    cast.field("content", cast.as_binary, file)
  case envoy.get("EYG_SCREEN_CAPTURE") {
    Ok("1") -> {
      let assert Ok(v.Tagged("Ok", frame)) = send(Screen(screen.Capture))
      let assert Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bits>>) =
        cast.field("content", cast.as_binary, frame)
      Nil
    }
    _ -> Nil
  }
}
