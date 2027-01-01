import eyg/interpreter/value as v
import eyg/sdk/data
import gleam/dict
import gleam/json

fn round_trip(value) {
  let #(encoded, functions) = data.encode(value, dict.new())
  let encoded = json.to_string(encoded)
  let assert Ok(decoded) = json.parse(encoded, data.decoder(functions))
  assert value == decoded
  encoded
}

pub fn plain_values_test() {
  assert "-5" == round_trip(v.Integer(-5))
  assert "\"5\"" == round_trip(v.String("5"))
  assert "[1,2]" == round_trip(v.LinkedList([v.Integer(1), v.Integer(2)]))
  assert "{}" == round_trip(v.unit())
  assert "{\"a\":1}"
    == round_trip(v.Record(dict.from_list([#("a", v.Integer(1))])))
}

pub fn tagged_and_binary_test() {
  assert "{\"$tag\":\"Ok\",\"value\":{\"$binary\":\"/w==\"}}"
    == round_trip(v.ok(v.Binary(<<255>>)))
  // A record with the same fields as a tag in another language.
  assert "{\"tag\":\"Ok\",\"value\":1}"
    == round_trip(
      v.Record(
        dict.from_list([#("tag", v.String("Ok")), #("value", v.Integer(1))]),
      ),
    )
}

pub fn functions_are_numbered_test() {
  let add = v.Partial(v.Builtin("int_add"), [])
  let pair = v.LinkedList([add, v.tag("Ok")])
  assert "[{\"$function\":1},{\"$function\":2}]" == round_trip(pair)
}

pub fn invalid_values_test() {
  let parse = json.parse(_, data.decoder(dict.new()))
  let assert Error(_) = parse("1.5")
  let assert Error(_) = parse("null")
  let assert Error(_) = parse("true")
  let assert Error(_) = parse("{\"$function\":1}")
  let assert Error(_) = parse("{\"$binary\":\"*\"}")
  let assert Error(_) = parse("{\"$other\":1}")
}
