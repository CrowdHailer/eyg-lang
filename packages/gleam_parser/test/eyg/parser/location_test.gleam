import eyg/parser/location

pub fn lines_of_a_span_are_in_order_test() {
  let source = "let x = {\n  a: 1\n}\nx"
  assert location.source_context(source, #(8, 18))
    == [
      " 1 | let x = {\n             ^",
      " 2 |   a: 1\n     ^^^^^^",
      " 3 | }\n     ^",
    ]
}
