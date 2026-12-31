//// The direct CLI can use one explicitly selected local X11 display.
//// Each helper receives only the permission needed for this operation.

import gleam/bit_array
import gleam/int
import gleam/option.{Some}
import gleam/result
import loam/system
import touch_grass/exec
import touch_grass/process
import touch_grass/screen

pub fn run(
  command: screen.Command,
) -> system.Effect(Result(screen.Frame, String)) {
  let #(permission, flag) = case screen.is_capture(command) {
    True -> #("EYG_SCREEN_CAPTURE", "capture")
    False -> #("EYG_SCREEN_INPUT", "input")
  }
  use granted <- system.then(system.env(permission))
  case granted {
    Some("1") -> {
      use selected <- system.then(system.env("EYG_SCREEN_DISPLAY"))
      use display <- system.try(local_display(selected))
      use request <- system.try(screen.request(command))
      use program <- system.then(system.env("EYG_SCREEN"))
      let helper =
        exec.Input(
          program: option.unwrap(program, "eyg-screen"),
          arguments: ["local", flag],
          directory: "/",
          environment: [#("DISPLAY", display)],
        )
      use spawned <- system.Process(process.Spawn(helper, True, []))
      use child <- system.try(spawned)
      case child {
        process.Text(handle) -> {
          use result <- system.then(exchange(handle, display, request, command))
          use _ <- system.Process(process.Stop(handle))
          system.Done(result)
        }
        _ -> system.Done(Error("Invalid screen process handle"))
      }
    }
    _ ->
      system.Done(Error(
        "Screen " <> flag <> " denied. Set " <> permission <> "=1 to allow it",
      ))
  }
}

pub fn local_display(selected) {
  let invalid =
    Error("Set EYG_SCREEN_DISPLAY to a local X11 display such as :1")
  case selected {
    Some(":" <> number) -> {
      case int.parse(number) {
        Ok(n) if n >= 0 && n <= 65_535 ->
          case int.to_string(n) == number {
            True -> Ok(":" <> number)
            False -> invalid
          }
        _ -> invalid
      }
    }
    _ -> invalid
  }
}

fn exchange(handle, display, request, command) {
  use ready <- system.then(read(handle, 256))
  use ready <- system.try(ready)
  case ready == display {
    False -> system.Done(Error("Unexpected display from eyg-screen"))
    True -> {
      let line = bit_array.from_string(request <> "\n")
      use written <- system.Process(process.Write(handle, 0, line))
      use _ <- system.try(written)
      use reply <- system.map(read(handle, 6 * 1024 * 1024))
      result.try(reply, screen.reply(command, _))
    }
  }
}

fn read(handle, limit) {
  use response <- system.Process(process.Read(handle, 1, 10, 12_000, limit))
  use data <- system.try(response)
  let invalid = Error("Invalid response from eyg-screen")
  system.Done(case data {
    process.Bytes(bytes) ->
      case bit_array.to_string(bytes) {
        Ok("error " <> reason) -> Error(reason)
        Ok(line) -> Ok(line)
        _ -> invalid
      }
    _ -> invalid
  })
}
