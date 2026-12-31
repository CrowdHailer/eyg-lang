import gleam/option.{None, Some}
import loam/platform/computer
import loam/platform/screen as display
import loam/sandbox
import loam/system
import touch_grass/exec
import touch_grass/interface
import touch_grass/process
import touch_grass/screen

pub fn cli_only_test() {
  assert interface.take(computer.effects(), [screen.label]) == []
  let assert [_] = interface.take(computer.cli_effects(), [screen.label])
}

fn denied(command, machine) {
  let assert #(sandbox.Returned(Error(_)), _) =
    sandbox.run(display.run(command), machine)
}

pub fn grants_and_display_test() {
  let machine =
    sandbox.sandbox()
    |> sandbox.with_processes(fn(_) {
      panic as "denied command started a helper"
    })
    |> sandbox.with_env("DISPLAY", ":1")
  let capture = sandbox.with_env(machine, "EYG_SCREEN_CAPTURE", "1")
  denied(screen.Capture, capture)
  denied(
    screen.Capture,
    sandbox.with_env(capture, "EYG_SCREEN_DISPLAY", "host:1"),
  )
  let capture = sandbox.with_env(capture, "EYG_SCREEN_DISPLAY", ":1")
  denied(screen.Click(1, 2), capture)
  let input =
    machine
    |> sandbox.with_env("EYG_SCREEN_INPUT", "1")
    |> sandbox.with_env("EYG_SCREEN_DISPLAY", ":1")
  denied(screen.Capture, input)
  denied(screen.Type("a\ncapture"), input)
}

pub fn input_exchange_test() {
  let assert system.Env("EYG_SCREEN_INPUT", grant) =
    display.run(screen.Click(3, 4))
  let assert system.Env("EYG_SCREEN_DISPLAY", select) = grant(Some("1"))
  let assert system.Env("EYG_SCREEN", helper) = select(Some(":6"))
  let assert system.Process(process.Spawn(input, True, []), spawned) =
    helper(None)
  assert input
    == exec.Input("eyg-screen", ["local", "input"], "/", [#("DISPLAY", ":6")])
  let assert system.Process(process.Read("child", 1, 10, 12_000, 256), read) =
    spawned(Ok(process.Text("child")))

  let assert system.Process(process.Stop("child"), closed) =
    read(Error("timeout"))
  let assert system.Done(Error("timeout")) = closed(Ok(process.Success))
  let assert system.Process(process.Stop("child"), _) =
    read(Ok(process.Bytes(<<":7">>)))

  let assert system.Process(process.Write("child", 0, <<"click 3 4\n">>), write) =
    read(Ok(process.Bytes(<<":6">>)))
  let assert system.Process(
    process.Read("child", 1, 10, 12_000, 6_291_456),
    reply,
  ) = write(Ok(process.Success))
  let assert system.Process(process.Stop("child"), done) =
    reply(Ok(process.Bytes(<<"ok">>)))
  let assert system.Done(Ok(frame)) = done(Ok(process.Success))
  assert frame == screen.empty
}
