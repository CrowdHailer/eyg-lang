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
  system.SpawnWasm(input, system.Done)
}

fn prepare(origin, input: wasi_exec.Input, launch) {
  use path <- system.then(source_io.resolve_filepath(origin, input.directory))
  use directory <- system.try(path)
  launch(wasi_exec.Input(..input, directory:))
}
