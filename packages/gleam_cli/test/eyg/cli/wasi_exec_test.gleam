import eyg/cli/check
import eyg/cli/helpers
import loam/sandbox
import touch_grass/source

pub fn wasi_exec_types_test() {
  let command = fn(module, stdin) {
    source.Code(
      "match perform WasiExec({module: "
      <> module
      <> ", arguments: [], directory: \".\", stdin: "
      <> stdin
      <> "}) {
        Ok({exit, stdout, stderr}) -> { exit }
        Error(_) -> { 1 }
      }",
    )
  }
  let bytes = "!string_to_binary(\"\")"
  let assert #(sandbox.Returned(Ok(0)), _) =
    check.execute(command(bytes, bytes), helpers.config)
    |> sandbox.run(sandbox.sandbox())
  let assert #(sandbox.Returned(Error(_)), _) =
    check.execute(command("\"cid\"", bytes), helpers.config)
    |> sandbox.run(sandbox.sandbox())
  let assert #(sandbox.Returned(Error(_)), _) =
    check.execute(command(bytes, "\"\""), helpers.config)
    |> sandbox.run(sandbox.sandbox())
}
