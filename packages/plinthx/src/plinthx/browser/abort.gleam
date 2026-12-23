//// https://developer.mozilla.org/en-US/docs/Web/API/AbortController

import gleam/fetch

pub type Controller

@external(javascript, "./abort_ffi.mjs", "create")
pub fn create() -> Controller

@external(javascript, "./abort_ffi.mjs", "abort")
pub fn abort(controller: Controller) -> Nil

@external(javascript, "./abort_ffi.mjs", "request")
pub fn request(
  controller: Controller,
  request: fetch.FetchRequest,
) -> Result(fetch.FetchRequest, String)
