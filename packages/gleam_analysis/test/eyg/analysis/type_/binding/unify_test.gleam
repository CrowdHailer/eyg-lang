import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/binding/unify
import eyg/analysis/type_/isomorphic as t
import gleam/dict
import gleam/list
import gleeunit/should

// pub fn field_type_mismatch_test() {
//   let b = dict.new()
//   let want = t.record([#("height", t.Integer)])
//   let got = t.record([#("height", t.String)])
//   unify(want, got, 1, b)
//   |> should.be_error
//   |> debug.pretty_reason
//   |> should.equal("")
// }

// pub fn mismatched_open_rows_test() {
//   let b = dict.new()
//   let #(tail, b) = binding.mono(1, b)
//   let want =
//     t.Record(t.do_rows([#("age", t.String), #("height", t.Integer)], tail))
//   let got = t.Record(t.do_rows([#("age", t.String)], t.Empty))
//   unify(want, got, 1, b)
//   |> should.be_error
//   |> debug.pretty_reason
//   |> should.equal("")
// }

pub fn binding_types_in_tail_position_get_resolved_test() {
  let b = [
    #(0, binding.Bound(t.Integer)),
    #(1, binding.Bound(t.Empty)),
    #(2, binding.Bound(t.Record(t.RowExtend("foo", t.Var(0), t.Var(1))))),
    #(3, binding.Unbound(1)),
    #(4, binding.Unbound(1)),
  ]
  let have = t.Var(2)
  let want = t.Record(t.RowExtend("init", t.Var(4), t.Var(3)))
  let assert Error(#(reason, _)) =
    unify.unify_with_bindings(want, have, 1, dict.from_list(b))
  assert reason == error.MissingRow("init")
}

pub fn failed_unification_retains_temporary_row_variables_test() {
  let #(tail, bindings) = binding.mono(1, dict.new())
  let left = t.record([#("b", t.Integer), #("a", t.String)])
  let right = t.Record(t.RowExtend("a", t.Integer, tail))
  let assert Error(#(reason, bindings)) =
    unify.unify_with_bindings(left, right, 1, bindings)

  assert reason == error.TypeMismatch(t.String, t.Integer)
  let assert t.RowExtend("b", t.Integer, t.Var(rest)) =
    binding.resolve(tail, bindings)
  assert dict.get(bindings, rest) == Ok(binding.Unbound(1))
  let assert #(t.Var(next), _) = binding.mono(1, bindings)
  assert next > rest
}

// test that dont get stuck infinite loop
pub fn rows_with_the_same_common_tail_dont_unify_test() {
  let bindings = dict.new()
  let #(root, bindings) = binding.mono(1, bindings)

  unify.unify_with_bindings(
    t.RowExtend("A", t.Integer, root),
    t.RowExtend("B", t.String, root),
    1,
    bindings,
  )
  |> should.be_error()
}

pub fn effects_with_the_same_common_tail_dont_unify_test() {
  let bindings = dict.new()
  let #(root, bindings) = binding.mono(1, bindings)

  unify.unify_with_bindings(
    t.EffectExtend("A", #(t.Integer, t.unit), root),
    t.EffectExtend("B", #(t.String, t.unit), root),
    1,
    bindings,
  )
  |> should.be_error()
}

// As above with another label before the tail, or a solved variable.
pub fn rows_with_a_common_tail_behind_a_label_dont_unify_test() {
  let #(root, bindings) = binding.mono(1, dict.new())
  let assert #(t.Var(i) as solved, bindings) = binding.mono(1, bindings)
  let bindings =
    dict.insert(bindings, i, binding.Bound(t.RowExtend("C", t.Integer, root)))
  use rest <- list.each([t.RowExtend("C", t.Integer, root), solved])

  let a = t.RowExtend("A", t.Integer, rest)
  let b = t.RowExtend("B", t.String, root)
  let assert Error(#(error.SameTail(_, _), _)) =
    unify.unify_with_bindings(a, b, 1, bindings)
  let assert Error(#(error.SameTail(_, _), _)) =
    unify.unify_with_bindings(b, a, 1, bindings)
}

pub fn effects_with_a_common_tail_behind_a_label_dont_unify_test() {
  let #(root, bindings) = binding.mono(1, dict.new())
  let effect = fn(label, rest) {
    t.EffectExtend(label, #(t.Integer, t.unit), rest)
  }
  let a = effect("A", effect("C", root))
  let b = effect("B", root)
  let assert Error(#(error.TypeMismatch(_, _), _)) =
    unify.unify_with_bindings(a, b, 1, bindings)
  let assert Error(#(error.TypeMismatch(_, _), _)) =
    unify.unify_with_bindings(b, a, 1, bindings)
}

pub fn rows_with_a_common_tail_unify_in_any_order_test() {
  let #(root, bindings) = binding.mono(1, dict.new())
  let a = t.RowExtend("A", t.Integer, t.RowExtend("B", t.String, root))
  let b = t.RowExtend("B", t.String, t.RowExtend("A", t.Integer, root))
  let assert Ok(_) = unify.unify_with_bindings(a, b, 1, bindings)
}
