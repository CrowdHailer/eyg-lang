import eyg/interpreter/value as v
import gleam/dict
import gleam/option.{Some}
import touch_grass/file_system

pub fn wasi_exec_directory_is_absolute_for_policies_test() {
  let input = fn(directory) {
    v.Record(dict.from_list([#("directory", v.String(directory))]))
  }
  assert file_system.resolve_input(
      Some("/project/lib"),
      "WasiExec",
      input("../app"),
    )
    == Ok(input("/project/app"))
  assert file_system.resolve_input(Some("/"), "WasiExec", input("../app"))
    == Error(Nil)
}
