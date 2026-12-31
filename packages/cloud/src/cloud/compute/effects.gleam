//// The Cloud harness extends the portable computer interfaces.

import cloud/beam/box_session
import cloud/box/browser
import envoy
import eyg/interpreter/cast
import eyg/interpreter/evaluation
import eyg/interpreter/value as v
import gleam/bool
import gleam/dict
import gleam/list
import gleam/result
import touch_grass
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/process
import touch_grass/screen
import touch_grass/spawn_wasm
import touch_grass/wasi_exec
import unixfs/mfs

pub type Effect {
  Computer(computer.Effect)
  WasiExec(wasi_exec.Input)
  Browser(browser.Command)
  Screen(screen.Command)
  SpawnWasm(wasi_exec.Input, window: Bool)
  Process(process.Request)
}

fn extensions() {
  // Never include native Spawn, temporary directories or arbitrary descriptors.
  let channels =
    list.filter_map(process.effects(), fn(effect) {
      use gate <- result.map(case effect.name {
        "ProcessRead" -> Ok("process_read")
        "ProcessWrite" -> Ok("process_write")
        "ProcessStop" -> Ok("process_stop")
        _ -> Error(Nil)
      })
      #(touch_grass.map(effect, Process), gate)
    })
  [
    #(
      touch_grass.map(spawn_wasm.interface(), SpawnWasm(_, False)),
      "spawn_wasm",
    ),
    #(touch_grass.map(spawn_wasm.window(), SpawnWasm(_, True)), "window"),
    #(touch_grass.map(touch_grass.wasi_exec(), WasiExec), "wasi_exec"),
    #(touch_grass.map(browser.interface(), Browser), "browser"),
    ..channels
  ]
}

fn rules(extensions: List(#(interface.Interface(Effect, a), String))) {
  let common =
    list.map(computer.policy_spec(), fn(rule) {
      #(touch_grass.map(rule.0, Computer), rule.1)
    })
  // ByVariant omits the effect when neither gate is present.
  let display = #(
    touch_grass.map(screen.interface(), Screen),
    policy.ByVariant("Capture", "screen_capture", "screen_input"),
  )
  list.append(
    list.map(extensions, fn(item) { #(item.0, policy.PolicyField(item.1)) }),
    [display, ..common],
  )
}

pub fn policy_spec() -> List(#(interface.Interface(Effect, a), policy.Rule)) {
  rules(extensions())
}

/// Older box policies only expose capabilities they explicitly define.
pub fn policy_for(value) {
  extensions()
  |> list.filter(fn(extension) {
    result.is_ok(cast.field(extension.1, Ok, value))
  })
  |> rules
}

pub fn all() -> interface.Harness(Effect, meta) {
  list.map(policy_spec(), fn(rule) { rule.0 })
}

/// Validate before acquiring a session or recording a terminal pause.
pub fn session_request(effect: Effect) -> Result(box_session.Request, String) {
  case effect {
    Browser(command) ->
      result.map(browser.request(command), box_session.Browser)
    Screen(command) -> screen_request(command)
    Process(action) -> Ok(box_session.Process(action))
    Computer(_) | WasiExec(_) | SpawnWasm(..) ->
      Error("Invalid browser request")
  }
}

fn screen_request(
  command: screen.Command,
) -> Result(box_session.Request, String) {
  let #(permission, action) = case screen.is_capture(command) {
    True -> #("EYG_SCREEN_CAPTURE", "capture")
    False -> #("EYG_SCREEN_INPUT", "input")
  }
  case envoy.get(permission) {
    Ok("1") -> {
      use _ <- result.try(screen.request(command))
      case command {
        screen.Move(x, y) | screen.Click(x, y) if x >= 1280 || y >= 720 ->
          Error("Screen coordinates outside display")
        _ -> Ok(box_session.Screen(command))
      }
    }
    _ -> Error("Screen " <> action <> " denied")
  }
}

pub fn session_result(result: Result(browser.Value, String)) -> browser.Value {
  case result {
    Ok(v.Tagged("Ok", v.String(_)) as answer)
    | Ok(v.Tagged("Ok", v.Binary(_)) as answer)
    | Ok(v.Tagged("Ok", v.Record(_)) as answer)
    | Ok(v.Tagged("Error", v.String(_)) as answer) -> answer
    Ok(_) -> v.error(v.String("Invalid session response"))
    Error(reason) -> v.error(v.String(reason))
  }
}

/// A process grant never circumvents the module and directory restrictions
/// on foreground execution. Secondary gates must permit the exact request.
pub fn authorize_spawn(gates, input: wasi_exec.Input, window: Bool, meta) {
  use <- bool.guard(
    result.map(mfs.resolve_path([], input.directory), mfs.path_to_string)
      != Ok(input.directory),
    Error("Expected a canonical guest directory"),
  )
  let fields =
    dict.from_list([
      #("module", v.Binary(input.module)),
      #("directory", v.String(input.directory)),
      #("arguments", v.LinkedList(list.map(input.arguments, v.String))),
    ])
  let allow = fn(label, value) {
    case policy.decide(gates, label, value, meta) {
      evaluation.Done(policy.Perform(_, checked)) if checked == value -> Ok(Nil)
      _ -> Error(label <> " policy denied spawning this module")
    }
  }
  use _ <- result.try(allow(
    "WasiExec",
    v.Record(dict.insert(fields, "stdin", v.Binary(<<>>))),
  ))
  case window, envoy.get("EYG_WINDOW") {
    False, _ -> Ok(Nil)
    True, Ok("1") -> allow("SpawnWasm", v.Record(fields))
    True, _ -> Error("Window denied")
  }
}
