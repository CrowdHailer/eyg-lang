import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/dict
import gleam/list
import gleeunit/should
import morph/analysis

pub fn captured_list_length_does_not_grow_repl_bindings_test() {
  let check = fn(length) {
    let items = v.LinkedList(list.repeat(v.Integer(5), length))
    v.Closure("_", ir.variable("items"), [
      #("items", items),
      #("items", v.String("shadowed")),
    ])
    |> analysis.value_to_type(dict.new(), Nil)
  }
  let #(_, small) = check(1)
  let #(type_, large) = check(100)
  let assert t.Fun(_, t.Empty, t.List(t.Integer)) = type_
  assert dict.size(large) == dict.size(small)
}

pub fn builtin_to_type_test() {
  let bindings = dict.new()
  let #(t, _b) =
    v.Partial(v.Builtin("string_uppercase"), [])
    |> analysis.value_to_type(bindings, Nil)
  t
  |> should.equal(t.Fun(t.String, t.Empty, t.String))
}

pub fn partially_applied_builtin_to_type_test() {
  let bindings = dict.new()
  let #(t, _b) =
    v.Partial(v.Builtin("int_add"), [v.Integer(1)])
    |> analysis.value_to_type(bindings, Nil)
  t
  |> should.equal(t.Fun(t.Integer, t.Empty, t.Integer))
}

pub fn partially_applied_polymorphic_builtin_to_type_test() {
  let bindings = dict.new()
  let #(t, _b) =
    v.Partial(v.Builtin("equal"), [v.unit()])
    |> analysis.value_to_type(bindings, Nil)
  t
  |> should.equal(t.Fun(t.unit, t.Empty, t.boolean))
}
