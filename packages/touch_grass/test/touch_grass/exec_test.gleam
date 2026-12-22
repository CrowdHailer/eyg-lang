import eyg/interpreter/value as v
import gleam/dict
import gleam/option.{Some}
import touch_grass/exec
import touch_grass/file_system

fn variable(key, value) {
  v.Record(
    dict.from_list([#("key", v.String(key)), #("value", v.String(value))]),
  )
}

fn input(directory) {
  v.Record(
    dict.from_list([
      #("program", v.String("gleam")),
      #("arguments", v.LinkedList([v.String("test")])),
      #("directory", v.String(directory)),
      #(
        "environment",
        v.LinkedList([variable("PATH", "/bin"), variable("PATH", "/usr/bin")]),
      ),
    ]),
  )
}

pub fn decode_test() {
  let assert Ok(decoded) = exec.decode(input("/project"))
  assert decoded
    == exec.Input(
      program: "gleam",
      arguments: ["test"],
      directory: "/project",
      environment: [#("PATH", "/bin"), #("PATH", "/usr/bin")],
    )
  assert exec.variable(decoded, "PATH") == Ok("/usr/bin")
  assert exec.variable(decoded, "HOME") == Error(Nil)
}

pub fn decode_rejects_a_variable_without_a_value_test() {
  let input =
    v.Record(
      dict.from_list([
        #("program", v.String("gleam")),
        #("arguments", v.LinkedList([])),
        #("directory", v.String(".")),
        #(
          "environment",
          v.LinkedList([v.Record(dict.from_list([#("key", v.String("PATH"))]))]),
        ),
      ]),
    )
  let assert Error(_) = exec.decode(input)
}

pub fn encode_test() {
  let assert v.Tagged("Ok", v.Record(fields)) =
    exec.encode(Ok(exec.Output(exit: 1, output: "failed")))
  assert dict.get(fields, "exit") == Ok(v.Integer(1))
  assert dict.get(fields, "output") == Ok(v.String("failed"))
  assert exec.encode(Error("not found")) == v.error(v.String("not found"))
}

pub fn directory_is_resolved_against_the_base_test() {
  let assert Ok(resolved) =
    file_system.resolve_input(Some("/home/me"), exec.label, input("project"))
  let assert Ok(decoded) = exec.decode(resolved)
  assert decoded.directory == "/home/me/project"
}
