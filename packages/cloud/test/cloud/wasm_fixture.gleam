import cloud/compute
import cloud/helpers
import cloud/storage
import simplifile
import unixfs/mfs

/// A fresh box with an empty directory and the echo command.
pub fn box(context, directory) {
  let assert Ok(module) =
    simplifile.read_bits("../wasi_runner/fixtures/echo.wasm")
  let assert Ok(bin) = mfs.path("/bin/echo.wasm")
  let assert Ok(path) = mfs.path(directory)
  let assert Ok(stored) =
    storage.run(context, {
      use root <- mfs.then(mfs.make_directory_all(mfs.Directory([]), path))
      let assert Ok(root) = root
      use root <- mfs.then(compute.write(root, bin, module))
      let assert Ok(root) = root
      mfs.put(root)
    })
  let assert Ok(row) =
    compute.create_unnamed_box(context, helpers.hub(), stored.cid)
  row.entity_id
}

/// Load the command through the same file effect as any other program.
pub fn load(name, action) {
  "match perform ReadFile({path: \"/bin/"
  <> name
  <> "\", offset: 0, limit: 33554433}) {
    Ok(module) -> { "
  <> action
  <> " }
    Error(reason) -> { Error(reason) }
  }"
}

pub fn run_echo(directory, stdin) {
  load("echo.wasm", "perform WasiExec({
    module, arguments: [], directory: \"" <> directory <> "\",
    stdin: !string_to_binary(\"" <> stdin <> "\")
  })")
}
