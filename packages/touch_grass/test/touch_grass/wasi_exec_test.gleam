import eyg/interpreter/value as v
import gleam/dict
import touch_grass/wasi_exec

pub fn decode_test() {
  let input =
    v.Record(
      dict.from_list([
        #("module", v.Binary(<<0, 97, 115, 109, 255>>)),
        #("arguments", v.LinkedList([v.String("compile"), v.String("erlang")])),
        #("directory", v.String("/project")),
        #("stdin", v.Binary(<<>>)),
      ]),
    )
  assert wasi_exec.decode(input)
    == Ok(
      wasi_exec.Input(
        module: <<0, 97, 115, 109, 255>>,
        arguments: ["compile", "erlang"],
        directory: "/project",
        stdin: <<>>,
      ),
    )
}

pub fn decode_rejects_non_string_arguments_test() {
  let input =
    v.Record(
      dict.from_list([
        #("module", v.Binary(<<0, 97, 115, 109, 255>>)),
        #("arguments", v.LinkedList([v.Integer(1)])),
        #("directory", v.String("/")),
        #("stdin", v.Binary(<<>>)),
      ]),
    )
  let assert Error(_) = wasi_exec.decode(input)
}

pub fn encode_test() {
  let assert v.Tagged("Ok", v.Record(fields)) =
    wasi_exec.encode(
      Ok(wasi_exec.Output(exit: 1, stdout: <<"o">>, stderr: <<>>)),
    )
  assert dict.get(fields, "exit") == Ok(v.Integer(1))
  assert dict.get(fields, "stdout") == Ok(v.Binary(<<"o">>))
  assert wasi_exec.encode(Error("no")) == v.error(v.String("no"))
}
