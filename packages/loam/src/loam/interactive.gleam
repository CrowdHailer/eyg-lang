//// Interpret ordinary EYG thunks up to their next wait. Only the serialized
//// update may draw; a task never gets a mutable reference to the model.

import eyg/interpreter/break
import eyg/interpreter/cast
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import gleam/dict
import gleam/fetch
import gleam/javascript/promise.{type Promise}
import gleam/result.{try}
import gleam/string
import loam/reactor.{type Slot, type Terminal, type Value}
import loam/source as source_io
import loam/system
import simplifile
import touch_grass/fetch as http
import touch_grass/file_system/read_file
import touch_grass/sleep
import touch_grass/source

@target(erlang)
pub fn start(
  _input: Value,
  _location: source.Location,
) -> system.Effect(Value) {
  system.Done(
    v.error(v.String("Interactive sessions require the JavaScript CLI")),
  )
}

@target(javascript)
pub fn start(input: Value, location: source.Location) -> system.Effect(Value) {
  let session = {
    use update <- try(cast.field("update", callable, input))
    use initial <- try(plan(input, location))
    Ok(
      reactor.Session(initial, fn(terminal, state, action) {
        expression.call(update, [#(state, location), #(action, location)])
        |> commit(terminal, location)
        |> result.map_error(simple_debug.describe)
      }),
    )
  }
  case session {
    Error(reason) ->
      system.Done(v.error(v.String(simple_debug.describe(reason))))
    Ok(session) ->
      system.Interactive(session, fn(result) {
        system.Done(case result {
          Ok(state) -> v.ok(state)
          Error(reason) -> v.error(v.String(reason))
        })
      })
  }
}

fn callable(value) {
  case value {
    v.Closure(..) | v.Partial(..) -> Ok(value)
    _ -> Error(break.NotAFunction(value))
  }
}

fn plan(input, location) {
  use state <- try(cast.field("state", cast.any, input))
  use tasks <- try(cast.field("tasks", cast.any, input))
  use tasks <- try(
    cast.as_list_of(tasks, fn(task) {
      use id <- try(cast.field("id", cast.as_string, task))
      use run <- try(cast.field("run", callable, task))
      Ok(
        reactor.Task(id, fn(slot) {
          expression.call(run, [#(v.unit(), location)]) |> advance(slot)
        }),
      )
    }),
  )
  Ok(reactor.Plan(state, tasks))
}

fn commit(step, terminal, location) {
  case step {
    Ok(next) -> plan(next, location)
    Error(#(break.UnhandledEffect("Draw", lift), _, env, k)) -> {
      use lines <- try(cast.as_list_of(lift, cast.as_string))
      let _ = draw(terminal, lines)
      commit(expression.resume(v.unit(), env, k), terminal, location)
    }
    Error(#(reason, _, _, _)) -> Error(reason)
  }
}

fn advance(step, slot) -> Promise(Result(Value, String)) {
  case step {
    Ok(action) -> promise.resolve(Ok(action))
    Error(#(break.UnhandledEffect(label, lift), location, env, k)) -> {
      case wait(label, lift, location, slot) {
        Error(reason) -> promise.resolve(Error(simple_debug.describe(reason)))
        Ok(work) -> {
          use value <- promise.await(work)
          case active(slot) {
            False -> promise.resolve(Error("Cancelled"))
            True -> advance(expression.resume(value, env, k), slot)
          }
        }
      }
    }
    Error(#(reason, _, _, _)) ->
      promise.resolve(Error(simple_debug.describe(reason)))
  }
}

fn wait(label, lift, location: source.Location, slot) {
  case label {
    "NextKey" -> {
      use Nil <- try(cast.as_unit(lift, Nil))
      Ok(promise.map(next_key(slot), v.String))
    }
    "NextResize" -> {
      use Nil <- try(cast.as_unit(lift, Nil))
      Ok(
        promise.map(next_resize(slot), fn(size) {
          v.Record(
            dict.from_list([
              #("rows", v.Integer(size.0)),
              #("columns", v.Integer(size.1)),
            ]),
          )
        }),
      )
    }
    "Sleep" -> {
      use ms <- try(sleep.decode(lift))
      Ok(promise.map(delay(slot, ms), sleep.encode))
    }
    "Fetch" -> {
      use request <- try(http.decode(lift))
      let request = fetch.bitarray_request_to_fetch_request(request)
      let response =
        fetch.raw_send(cancellable(slot, request))
        |> promise.try_await(fn(raw) {
          fetch.read_bytes_body(fetch.from_fetch_response(raw))
        })
      Ok(
        promise.map(response, fn(res) {
          http.encode(result.map_error(res, string.inspect))
        }),
      )
    }
    "ReadFile" -> {
      use read_file.Input(path, offset, limit) <- try(read_file.decode(lift))
      let contents =
        source_io.resolve_filepath(location.origin, path)
        |> system.run
        |> promise.try_await(fn(path) {
          use result <- promise.map(read_at_offset(path, offset, limit))
          result.map_error(result, simplifile.describe_error)
        })
      Ok(promise.map(contents, read_file.encode))
    }
    _ -> Error(break.UnhandledEffect(label, lift))
  }
}

@external(javascript, "./internal/file_ffi.mjs", "readAtOffsetAsync")
fn read_at_offset(
  path: String,
  offset: Int,
  limit: Int,
) -> Promise(Result(BitArray, simplifile.FileError))

@external(javascript, "./reactor_ffi.mjs", "active")
fn active(slot: Slot) -> Bool

@external(javascript, "./reactor_ffi.mjs", "nextKey")
fn next_key(slot: Slot) -> Promise(String)

@external(javascript, "./reactor_ffi.mjs", "nextResize")
fn next_resize(slot: Slot) -> Promise(#(Int, Int))

@external(javascript, "./reactor_ffi.mjs", "delay")
fn delay(slot: Slot, ms: Int) -> Promise(Nil)

@external(javascript, "./reactor_ffi.mjs", "cancellable")
fn cancellable(slot: Slot, request: fetch.FetchRequest) -> fetch.FetchRequest

@external(javascript, "./reactor_ffi.mjs", "draw")
fn draw(terminal: Terminal, lines: List(String)) -> Nil
