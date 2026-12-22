import gleam/javascript/promise.{type Promise}
import touch_grass/process

pub type Scope

@external(javascript, "./process_ffi.mjs", "withScope")
pub fn with_scope(run: fn(Scope) -> Promise(a)) -> Promise(a)

@external(javascript, "./process_ffi.mjs", "perform")
pub fn perform(
  scope: Scope,
  input: process.Request,
) -> Promise(Result(process.Response, String))

@external(javascript, "./process_ffi.mjs", "close")
pub fn close(scope: Scope) -> Promise(Nil)
