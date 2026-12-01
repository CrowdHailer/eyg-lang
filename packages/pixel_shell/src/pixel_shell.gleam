//// Android is a display/input backend for the same state machine as `eyg tui`.

import etui/backend
import etui/buffer
import etui/geometry
import etui/input
import eyg/analysis/type_/isomorphic as t
import eyg/cli/etui/widgets/combobox
import eyg/cli/tui/state
import eyg/cli/tui/view
import eyg/hub/cache
import eyg/interpreter/value as v
import gleam/bit_array
import gleam/dict
import gleam/dynamic/decode
import gleam/http/response
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import loam/execute
import loam/system
import midas/effect
import ogre/origin
import sha256
import simplifile

pub fn init() {
  let effects = [
    #("WifiList", #(t.unit, t.result(t.List(t.String), t.String))),
    #("WifiScan", #(t.unit, t.result(t.String, t.String))),
    #(
      "WifiConnect",
      #(
        t.record([#("name", t.String), #("password", t.String)]),
        t.result(t.String, t.String),
      ),
    ),
    #("TakePhoto", #(t.unit, t.result(t.String, t.String))),
  ]
  state.init_host(
    [],
    execute.State(origin.https("eyg.run"), cache.empty(), store: None),
    state.Embedded(effects),
  )
}

pub fn frame(s, cols, rows) {
  view.render(s, geometry.rect_new(0, 0, cols, rows)) |> buffer.to_ansi
}

pub fn tap(s: state.State, cols, rows, x, y) {
  case s.mode {
    state.PickRelease(box, _)
    | state.PickSingle(box, _)
    | state.PickImport(box, ..) -> {
      let r = view.picker_rect(geometry.rect_new(0, 0, cols, rows))
      let offset = case box.error {
        Some(_) -> 3
        _ -> 2
      }
      case x > r.position.x && x < r.position.x + r.size.width - 1 {
        False -> s
        True ->
          case
            combobox.visible_choice(
              box,
              y - r.position.y - offset,
              r.size.height - offset - 1,
            )
          {
            Ok(#(choice, _)) ->
              s
              |> dispatch(state.Input(backend.KeyPress("ctrl+u")))
              |> dispatch(state.Input(backend.Paste(choice)))
              |> dispatch(state.Input(backend.KeyPress("enter")))
            Error(_) -> s
          }
      }
    }
    _ -> s
  }
}

pub fn terminal_input(s, data) {
  // Each call is one complete xterm onData event (including lone Escape).
  let input.Parsed(events, remainder) = input.parse(data)
  list.fold(list.append(events, input.flush(remainder)), s, fn(s, ev) {
    dispatch(s, state.Input(ev))
  })
}

fn dispatch(s, event) {
  let #(s, tasks) = state.update(s, event)
  list.fold(tasks, s, service)
}

pub fn refresh(s: state.State) {
  let runner = s.execute_state
  let runner = execute.State(..runner, cache: cache.pull(runner.cache))
  dispatch(state.State(..s, execute_state: runner), state.Input(backend.Tick))
}

@external(javascript, "./hub.mjs", "read")
fn read(
  path: String,
  then: fn(Int, String) -> fn(state.State) -> state.State,
) -> Nil

fn service(s, task) {
  case task {
    system.Done(msg) -> dispatch(s, state.Task(msg))
    system.Cwd(k) -> service(s, k(Ok("/")))
    system.ReadDirectory(_, k) -> service(s, k(Ok([])))
    system.ReadFile(_, k) -> service(s, k(Error("File unavailable")))
    system.FileInfo(_, k) -> service(s, k(Error(simplifile.Enoent)))
    system.Hash(effect.Sha256, bytes, k) -> service(s, k(sha256.hash(bytes)))
    system.Fetch(req, k) -> {
      let path =
        req.path
        <> case req.query {
          Some(q) if q != "" -> "?" <> q
          _ -> ""
        }
      read(path, fn(status, text) {
        let result = case status {
          0 -> Error(effect.NetworkError("Registry unavailable"))
          _ -> Ok(response.Response(status, [], bit_array.from_string(text)))
        }
        fn(latest) { service(latest, k(result)) }
      })
      s
    }
    _ -> state.State(..s, message: Some("Desktop service unavailable"))
  }
}

pub type Pending {
  Idle
  Request(id: Int, label: String, argument: json.Json)
  Invalid(id: Int, label: String, message: String)
}

pub fn pending(s: state.State) {
  case s.mode {
    state.Running(state.Handling(id, label, lift), ..) ->
      case label, lift {
        "WifiConnect", v.Record(fields) ->
          case dict.get(fields, "name"), dict.get(fields, "password") {
            Ok(v.String(name)), Ok(v.String(pass)) ->
              Request(
                id,
                label,
                json.object([
                  #("name", json.string(name)),
                  #("password", json.string(pass)),
                ]),
              )
            _, _ ->
              Invalid(id, label, "Expected {name: String, password: String}")
          }
        _, v.Record(fields)
          if label == "TakePhoto" || label == "WifiList" || label == "WifiScan"
        ->
          case dict.size(fields) {
            0 -> Request(id, label, json.object([]))
            _ -> Invalid(id, label, "Expected {}")
          }
        _, _ -> Invalid(id, label, "Invalid effect argument")
      }
    _ -> Idle
  }
}

pub fn reply(s, id, label, json) {
  let ok = case label {
    "WifiList" ->
      decode.map(decode.list(decode.string), fn(names) {
        v.LinkedList(list.map(names, v.String))
      })
    _ -> decode.map(decode.string, v.String)
  }
  let decoder =
    decode.one_of(decode.at(["ok"], decode.map(ok, v.ok)), or: [
      decode.at(
        ["error"],
        decode.map(decode.string, fn(s) { v.error(v.String(s)) }),
      ),
    ])
  let value = case json.parse(json, decoder) {
    Ok(v) -> v
    Error(_) -> v.error(v.String("Invalid Android reply"))
  }
  dispatch(s, state.Task(state.EffectHandled(id, value)))
}
