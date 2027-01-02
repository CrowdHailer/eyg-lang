//// A role is a policy with a name supplied by the host and a colour for display.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/state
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
  type_with_policy(policy.type_(rules))
}

/// The role's policy may need initialising before the host can decode its gates.
pub fn type_with_policy(policy_type) {
  let variants = list.map(colours, fn(colour) { #(colour.0, t.unit) })
  t.record([#("colour", t.union(variants)), #("policy", policy_type)])
}

pub fn fields(value: state.Value(meta)) {
  use colour <- result.try(cast.field("colour", as_colour, value))
  use policy <- result.map(cast.field("policy", Ok, value))
  #(colour, policy)
}

pub fn decode(
  name: String,
  value: state.Value(meta),
  rules: List(#(interface.Interface(effect, meta), policy.Rule)),
) -> Result(Role(effect, meta), state.Reason(meta)) {
  use #(colour, gates) <- result.try(fields(value))
  use policy <- result.map(policy.decode_policy(rules, gates))
  Role(name:, colour:, policy:)
}

fn as_colour(value) {
  list.map(colours, fn(colour) { #(colour.0, cast.as_unit(_, colour.1)) })
  |> cast.as_variant(value, _)
}
