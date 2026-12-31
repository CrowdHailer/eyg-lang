//// Synchronous commands operate on the selected directory. Only interactive
//// guests use a disposable UnixFS snapshot.

import envoy
import filepath
import gleam/dict.{type Dict}
import gleam/javascript/promise.{type Promise}
import gleam/javascript/promisex
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/internal/process
import multiformats/cid/v1
import simplifile
import touch_grass/exec
import touch_grass/wasi_exec
import unixfs
import unixfs/mfs
import unixfs/wasi

type Blocks =
  Dict(v1.Cid, mfs.Entry)

type Snapshot {
  Snapshot(blocks: Blocks, bytes_left: Int, entries_left: Int)
}

type Session {
  Session(blocks: Blocks, interactive: Bool, stdout: BitArray, stderr: BitArray)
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
  serve(send, receive, Session(dict.new(), False, <<>>, <<>>))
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

/// Interactive guests own a private snapshot. None of their writes reach disk.
pub fn spawn(
  scope: process.Scope,
  input: wasi_exec.Input,
  display: Option(String),
  limits: wasi_exec.Limits,
) -> Promise(Result(String, String)) {
  use Nil <- promisex.try_sync(wasi_exec.check_module(input.module))
  use #(root, blocks) <- promisex.try_sync(snapshot(input.directory))
  let session = Session(blocks, True, <<>>, <<>>)
  let args = wasi_exec.arguments(root, limits, input.arguments)
  use command <- promisex.try_sync(command(args))
  let command = case display {
    None ->
      exec.Input(..command, arguments: ["--interactive", ..command.arguments])
    Some(name) -> {
      // Only the trusted helper sees these settings. The guest has no environment.
      let helper = envoy.get("EYG_SCREEN") |> result.unwrap("eyg-screen")
      let home = envoy.get("HOME") |> result.unwrap("")
      let authority =
        envoy.get("XAUTHORITY") |> result.unwrap(home <> "/.Xauthority")
      let env = [
        #("DISPLAY", name),
        #("XAUTHORITY", authority),
        #("EYG_SCREEN", helper),
        ..command.environment
      ]
      exec.Input(..command, environment: env, arguments: [
        "--interactive",
        "--window",
        ..command.arguments
      ])
    }
  }
  use send, receive, ready, read, emit <- process.spawn_packets(scope, command)
  use Nil <- promise.try_await(send(<<"I">>))
  use Nil <- promise.try_await(send(<<"M", input.module:bits>>))
  let get = fn() { next_packet(send, receive, ready, read, emit) }
  use result <- promise.map(serve(send, get, session))
  result.replace(result, Nil)
}

fn next_packet(send, receive, ready, read, emit) {
  use packet <- promise.try_await(receive())
  let next = fn() { next_packet(send, receive, ready, read, emit) }
  case packet {
    <<"Y">> -> {
      ready()
      next()
    }
    <<"S">> -> {
      use bytes <- promise.try_await(read())
      use Nil <- promise.try_await(send(<<"I", bytes:bits>>))
      next()
    }
    <<"O", bytes:bits>> -> {
      emit(1, bytes)
      next()
    }
    <<"E", bytes:bits>> -> {
      emit(2, bytes)
      next()
    }
    _ -> promise.resolve(Ok(packet))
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
    wasi.Put(_) | wasi.Directory(_) if session.interactive -> next(session)
    wasi.Check(_) if session.interactive -> {
      // Interactive guests can read their private copy.
      use Nil <- promise.try_await(send(<<"A">>))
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

fn snapshot(path) {
  use _ <- result.try({
    use parent, name <- list.try_fold(filepath.split(path), "")
    let current = case parent {
      "" -> name
      _ -> filepath.join(parent, name)
    }
    use info <- result.try(file(simplifile.link_info(current)))
    case simplifile.file_info_type(info) {
      simplifile.Directory -> Ok(current)
      _ -> Error("Expected a directory without links: " <> current)
    }
  })
  let state = Snapshot(dict.new(), 67_108_864, 4096)
  use #(root, state) <- result.map(capture(path, state, 0))
  #(root.cid, state.blocks)
}

fn capture(
  path,
  state: Snapshot,
  depth,
) -> Result(#(mfs.Stored, Snapshot), String) {
  use info <- result.try(file(simplifile.link_info(path)))
  let state = Snapshot(..state, entries_left: state.entries_left - 1)
  case simplifile.file_info_type(info) {
    _ if state.entries_left < 0 || depth > 64 ->
      Error("WASI directory exceeds 4096 entries or 64 levels")
    simplifile.Directory -> {
      use names <- result.try(file(simplifile.read_directory(path)))
      use #(links, state) <- result.try({
        use #(links, state), name <- list.try_fold(names, #([], state))
        use segment <- result.try(
          unixfs.segment(name) |> result.replace_error("Invalid file name"),
        )
        use #(stored, state) <- result.try(capture(
          filepath.join(path, name),
          state,
          depth + 1,
        ))
        Ok(#([unixfs.Link(stored.cid, segment, stored.size), ..links], state))
      })
      Ok(store(mfs.Directory(links), state))
    }
    simplifile.File if depth > 0 && info.nlinks == 1 -> {
      case info.size > 33_554_432 || info.size > state.bytes_left {
        True -> Error("WASI snapshot exceeds 32 MiB per file or 64 MiB total")
        False -> {
          use bytes <- result.try(file(simplifile.read_bits(path)))
          Ok(store(
            mfs.File(bytes),
            Snapshot(..state, bytes_left: state.bytes_left - info.size),
          ))
        }
      }
    }
    _ -> Error("Expected a directory of regular files without links: " <> path)
  }
}

fn store(entry, state: Snapshot) {
  let stored = mfs.identify(entry)
  let blocks = dict.insert(state.blocks, stored.cid, entry)
  #(stored, Snapshot(..state, blocks:))
}

fn file(outcome) {
  result.map_error(outcome, simplifile.describe_error)
}
