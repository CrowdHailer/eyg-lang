//// A role is a policy with a name supplied by the host and a colour for display.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/state
import eyg/ir/tree as ir
import gleam/list
import gleam/result
import touch_grass/interface
import touch_grass/policy

pub type Role(effect, meta) {
  Role(name: String, colour: Colour, policy: policy.Policy(effect, meta))
}

pub type Colour {
  Red
  Green
  Yellow
  Blue
  Magenta
  Cyan
}

const colours = [
  #("Red", Red),
  #("Green", Green),
  #("Yellow", Yellow),
  #("Blue", Blue),
  #("Magenta", Magenta),
  #("Cyan", Cyan),
]

pub fn type_(rules: List(#(interface.Interface(_, _), policy.Rule))) {
  let variants = list.map(colours, fn(colour) { #(colour.0, t.unit) })
  t.record([
    #("colour", t.union(variants)),
    #("policy", policy.start_type(rules)),
  ])
}

/// A role from the source of only a policy.
pub fn from_policy(policy: ir.Node(meta)) -> ir.Node(meta) {
  let meta = policy.1
  let colour =
    ir.record([#("colour", ir.tagged("Cyan", ir.unit()))])
    |> ir.map_annotation(fn(_) { meta })
  let extend = #(ir.Apply(#(ir.Extend("policy"), meta), policy), meta)
  #(ir.Apply(extend, colour), meta)
}

/// The policy is returned as the function that starts it.
pub fn decode(
  value: state.Value(meta),
) -> Result(#(Colour, state.Value(meta)), state.Reason(meta)) {
  use colour <- result.try(cast.field("colour", as_colour, value))
  use start <- result.map(cast.field("policy", Ok, value))
  #(colour, start)
}

fn as_colour(value) {
  list.map(colours, fn(colour) { #(colour.0, cast.as_unit(_, colour.1)) })
  |> cast.as_variant(value, _)
}
