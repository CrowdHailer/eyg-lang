import eyg/interpreter/value as v
import gleam/dict
import touch_grass/run_wasm

pub fn decode_test() {
  let input =
    v.Record(
      dict.from_list([
        #("module", v.String("bafkreia")),
        #("arguments", v.LinkedList([v.String("compile"), v.String("erlang")])),
        #("directory", v.String("/project")),
        #("stdin", v.Binary(<<>>)),
      ]),
    )
  assert run_wasm.decode(input)
    == Ok(
      run_wasm.Input(
        module: "bafkreia",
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
        #("module", v.String("bafkreia")),
        #("arguments", v.LinkedList([v.Integer(1)])),
        #("directory", v.String("/")),
        #("stdin", v.Binary(<<>>)),
      ]),
    )
  let assert Error(_) = run_wasm.decode(input)
}

pub fn encode_test() {
  let assert v.Tagged("Ok", v.Record(fields)) =
    run_wasm.encode(Ok(run_wasm.Output(exit: 1, stdout: <<"o">>, stderr: <<>>)))
  assert dict.get(fields, "exit") == Ok(v.Integer(1))
  assert dict.get(fields, "stdout") == Ok(v.Binary(<<"o">>))
  assert run_wasm.encode(Error("no")) == v.error(v.String("no"))
}
