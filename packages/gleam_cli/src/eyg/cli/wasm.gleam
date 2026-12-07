//// Keep WebAssembly modules on this computer for the `RunWasm` effect.

import filepath
import loam/platform/run_wasm
import loam/system
import simplifile

/// Copy a module into the store and print the CID programs reference it by.
pub fn add(file: String) -> system.Effect(Result(Int, String)) {
  use cwd <- system.then(system.cwd())
  use cwd <- system.try(cwd)
  let path = case file {
    "/" <> _ -> file
    _ -> filepath.join(cwd, file)
  }
  use info <- system.then(system.file_info(path))
  use size <- system.try(case info {
    Ok(system.Metadata(simplifile.File, size)) -> Ok(size)
    _ -> Error("error: no such file: " <> file)
  })
  use bytes <- system.then(system.read_file_range(path, 0, size))
  use bytes <- system.try(case bytes {
    Ok(bytes) -> Ok(bytes)
    Error(reason) -> Error(system.format_file_error(file, reason))
  })
  use cid <- system.then(run_wasm.add(bytes))
  use cid <- system.try(cid)
  use Nil <- system.map(system.stdout(cid))
  Ok(0)
}
