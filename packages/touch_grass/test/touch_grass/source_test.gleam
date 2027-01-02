import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/list
import touch_grass/source

/// A list is JSON as well, its first item is not the kind of an expression.
pub fn list_is_not_a_serialised_program_test() {
  use code <- list.each(["[\"a\", \"b\"]", "[\"u\"]", "\"u\"", "5", "{}"])
  let assert Ok(program) = source.parse(code, source.Inline)
  assert source.code(program.1) == code
}

pub fn serialised_program_test() {
  let program = ir.call(ir.builtin("int_add"), [ir.integer(1)])
  let assert Ok(found) =
    source.parse(" " <> dag_json.to_string(program), source.Inline)
  assert ir.clear_annotation(found) == program
}
