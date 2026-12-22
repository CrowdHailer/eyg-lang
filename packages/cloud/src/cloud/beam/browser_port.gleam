//// Each submission owns one evaluator, even across short-lived terminal tasks.

import cloud/box/browser.{type Value}
import eyg/interpreter/cast
import eyg/interpreter/value as v

pub type Send =
  fn(Value) -> Result(Value, String)

pub type Session

@external(erlang, "cloud_browser_ffi", "start")
pub fn start() -> Session

@external(erlang, "cloud_browser_ffi", "send")
pub fn send(session: Session, request: Value) -> Result(Value, String)

@external(erlang, "cloud_browser_ffi", "close")
pub fn close(session: Session) -> Nil

@external(erlang, "cloud_browser_ffi", "with_session")
pub fn with_session(run: fn(Send) -> a) -> a

/// Offline release smoke check, including the EYG driver and PNG decoder.
pub fn check() {
  use send <- with_session
  let assert Ok(v.Tagged("Ok", page)) = send(v.Tagged("Screenshot", v.unit()))
  let assert Ok(file) = cast.field("file", cast.any, page)
  let assert Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bits>>) =
    cast.field("content", cast.as_binary, file)
  Nil
}
