import gleam/option.{None, Some}
import loam/platform/screen
import loam/source as source_io
import loam/system
import touch_grass/process
import touch_grass/source
import touch_grass/wasi_exec

pub fn run(
  origin: source.Origin,
  input: wasi_exec.Input,
) -> system.Effect(Result(wasi_exec.Output, String)) {
  use input <- prepare(origin, input)
  system.WasiExec(input, system.Done)
}

pub fn spawn(
  origin: source.Origin,
  input: wasi_exec.Input,
) -> system.Effect(Result(process.Response, String)) {
  use input <- prepare(origin, input)
  system.SpawnWasm(input, None, system.Done)
}

/// A window is an additional permission independent of screen capture and
/// input. Never infer permission or display selection from ambient DISPLAY.
pub fn window(
  origin: source.Origin,
  input: wasi_exec.Input,
) -> system.Effect(Result(process.Response, String)) {
  use permission <- system.then(system.env("EYG_WINDOW"))
  case permission {
    Some("1") -> {
      use selected <- system.then(system.env("EYG_SCREEN_DISPLAY"))
      use display <- system.try(screen.local_display(selected))
      use input <- prepare(origin, input)
      system.SpawnWasm(input, Some(display), system.Done)
    }
    _ -> system.Done(Error("Window denied. Set EYG_WINDOW=1 to allow it"))
  }
}

fn prepare(origin, input: wasi_exec.Input, launch) {
  use path <- system.then(source_io.resolve_filepath(origin, input.directory))
  use directory <- system.try(path)
  launch(wasi_exec.Input(..input, directory:))
}
