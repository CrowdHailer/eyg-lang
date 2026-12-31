//// Bridge between the per-submission evaluator and the trusted session.eyg
//// module. Only the answer leaves the process that owns the browser.

import cloud/beam/browser_files
import cloud/beam/driver
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/result
import touch_grass/interface
import touch_grass/process

pub opaque type Session {
  Session(
    directory: String,
    proxy: String,
    step: driver.Value,
    state: driver.Value,
  )
}

pub fn start(
  root: String,
  dir: String,
  proxy: String,
  display: #(String, String),
) -> Result(Session, String) {
  let config =
    v.Record(
      dict.from_list([
        #("dir", v.String(dir)),
        #("proxy", v.String(proxy)),
        #("path", v.String("/usr/bin:/bin")),
        #("program", v.String("chromium")),
      ]),
    )
  use module <- result.try(
    driver.load(root)
    |> result.replace_error("Browser driver modules unavailable"),
  )
  let mode = case display {
    #("", _) -> v.Tagged("Headless", v.unit())
    #(name, authority) ->
      v.Tagged(
        "X11",
        v.Record(
          dict.from_list([
            #("name", v.String(name)),
            #("authority", v.String(authority)),
          ]),
        ),
      )
  }
  use start <- result.try(field(module, "start_on"))
  use step <- result.try(field(module, "step"))
  use state <- result.try(
    driver.call(start, [config, mode], host(dir, proxy))
    |> result.replace_error("Cannot start Chromium."),
  )
  case state {
    v.Record(_) -> Ok(Session(dir, proxy, step, state))
    _ -> Error("Invalid browser driver state")
  }
}

pub fn step(
  session: Session,
  command: driver.Value,
) -> Result(#(Session, driver.Value), String) {
  use output <- result.try(
    driver.call(
      session.step,
      [session.state, command],
      host(session.directory, session.proxy),
    )
    |> result.replace_error("Browser driver failed"),
  )
  use state <- result.try(field(output, "state"))
  use answer <- result.try(field(output, "answer"))
  case state, answer {
    v.Record(_), v.Tagged("Ok", v.Record(_))
    | v.Record(_), v.Tagged("Error", v.String(_))
    -> Ok(#(Session(..session, state:), answer))
    _, _ -> Error("Invalid browser driver response")
  }
}

fn field(record, name) {
  cast.field(name, cast.any, record)
  |> result.replace_error("Missing browser driver field " <> name)
}

// This handler is installed only for the shipped EYG module. It accepts one
// Chromium pipe with a private profile and the host's mandatory egress proxy.
@external(erlang, "cloud_chromium_ffi", "perform")
fn pipe(
  dir: String,
  proxy: String,
  action: process.Request,
) -> Result(process.Response, String)

fn host(dir, proxy) {
  fn(label, input) {
    case label {
      "BrowserFile" -> browser_files.perform(dir, label, input)
      _ -> {
        use action <- result.map(
          interface.cast(process.effects(), label, input)
          |> result.replace_error("Invalid driver effect " <> label),
        )
        pipe(dir, proxy, action) |> process.encode
      }
    }
  }
}
