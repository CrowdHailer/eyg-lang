//// Run a command directly in the local directory.

import envoy
import gleam/dict.{type Dict}
import gleam/javascript/promise.{type Promise}
import gleam/javascript/promisex
import gleam/list
import gleam/result
import gleam/string
import loam/internal/process
import multiformats/cid/v1
import touch_grass/exec
import touch_grass/wasi_exec
import unixfs/mfs
import unixfs/wasi

type Blocks =
  Dict(v1.Cid, mfs.Entry)

type Session {
  Session(blocks: Blocks, stdout: BitArray, stderr: BitArray)
}

pub fn run(
  scope: process.Scope,
  input: wasi_exec.Input,
  limits: wasi_exec.Limits,
) -> Promise(Result(wasi_exec.Output, String)) {
  use Nil <- promisex.try_sync(wasi_exec.check_module(input.module))
  let args = wasi_exec.local_arguments(input.directory, limits, input.arguments)
  use command <- promisex.try_sync(command(args))
  use send, receive <- process.with_packets(scope, command)
  use Nil <- promise.try_await(send(<<"I", input.stdin:bits>>))
  use Nil <- promise.try_await(send(<<"M", input.module:bits>>))
  serve(send, receive, Session(dict.new(), <<>>, <<>>))
}

fn command(args) {
  case list.any(args, string.contains(_, "\u{0}")) {
    True -> Error("arguments cannot contain NUL")
    False -> {
      let program = envoy.get("EYG_WASI_RUN") |> result.unwrap("eyg-wasi-run")
      let path = envoy.get("PATH") |> result.unwrap("/usr/bin:/bin")
      Ok(exec.Input(program, args, "/", [#("PATH", path)]))
    }
  }
}

fn serve(
  send: process.Send,
  receive: process.Receive,
  session: Session,
) -> Promise(Result(wasi_exec.Output, String)) {
  use packet <- promise.try_await(receive())
  use message <- promisex.try_sync(wasi.decode(packet, []))
  let next = fn(session) { serve(send, receive, session) }
  case message {
    wasi.Get(cid) -> {
      use entry <- promisex.try_sync(
        dict.get(session.blocks, cid)
        |> result.replace_error("eyg-wasi-run requested an unknown block"),
      )
      use Nil <- promise.try_await(send(<<"B", mfs.encode(entry):bits>>))
      next(session)
    }
    wasi.Put(_) | wasi.Directory(_) | wasi.Check(_) ->
      promise.resolve(Error(
        "Unexpected WASI filesystem packet for a local directory",
      ))
    wasi.Stdout(bytes) -> next(Session(..session, stdout: bytes))
    wasi.Stderr(bytes) -> next(Session(..session, stderr: bytes))
    wasi.Stopped(reason) -> promise.resolve(Error(reason))
    wasi.Exit(status) ->
      promise.resolve(
        Ok(wasi_exec.Output(status, session.stdout, session.stderr)),
      )
  }
}
