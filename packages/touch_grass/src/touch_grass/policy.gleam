//// Bind a host's effect rules to a runtime policy.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/builtin
import eyg/interpreter/cast
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import touch_grass/file_system
import touch_grass/interface
import touch_grass/source

/// Select the policy function that controls a host effect.
pub type Rule {
  PolicyField(String)
  /// Route one tag to its own gate and all other tags to a second gate.
  /// A gate cannot rewrite a request into the other group.
  ByVariant(tag: String, matching: String, other: String)
  Unchecked
}

pub type Condition(meta) {
  Gated(state.Value(meta))
  VariantGates(
    tag: String,
    matching: Option(state.Value(meta)),
    other: Option(state.Value(meta)),
  )
  Unrestricted
}

pub type Interface(a, meta) {
  Interface(interface: interface.Interface(a, meta), condition: Condition(meta))
}

pub type Policy(a, meta) =
  Dict(String, Interface(a, meta))

/// Expose the effects in a harness without user-supplied gates.
pub fn unrestricted(harness: interface.Harness(a, meta)) -> Policy(a, meta) {
  harness
  |> list.map(fn(effect) { #(effect.name, Interface(effect, Unrestricted)) })
  |> dict.from_list
}

/// The effect interfaces exposed by a policy.
pub fn interfaces(policy: Policy(a, meta)) -> interface.Harness(a, meta) {
  dict.values(policy) |> list.map(fn(gate) { gate.interface })
}

/// Filter a harness, the full set of interfaces on a platform, down to the supported set and the associated rule.
/// The rule links an interface to a field on a provided policy object.
/// Any interface in the harness not mentioned by a rule is filtered out and will not appear in type inference it can never be called.
pub fn match_rules(
  harness: interface.Harness(eff, meta),
  rules: List(#(String, Rule)),
) -> List(#(interface.Interface(eff, meta), Rule)) {
  list.filter_map(harness, fn(interface) {
    let interface.Interface(name:, ..) = interface
    case list.key_find(rules, name) {
      Ok(rule) -> Ok(#(interface, rule))
      Error(Nil) -> Error(Nil)
    }
  })
}

pub fn type_(rules: List(#(interface.Interface(_, _), Rule))) {
  let fields = {
    use #(interface, rule) <- list.flat_map(rules)
    let gate =
      t.Fun(
        interface.lift_type,
        t.Empty,
        t.union([
          #("Pass", interface.lift_type),
          #("Mock", interface.lower_type),
        ]),
      )
    case rule {
      PolicyField(field) -> [#(field, gate)]
      ByVariant(_, matching, other) -> [#(matching, gate), #(other, gate)]
      Unchecked -> []
    }
  }
  t.record(fields)
}

/// Check that policy construction and its gates are pure and match the rules.
/// The host supplies dependency types through the inference lookup requests.
pub fn check(
  source: ir.Node(meta),
  rules: List(#(interface.Interface(eff, meta), Rule)),
) -> infer.Step(infer.Analysis(meta)) {
  infer.pure()
  |> infer.with_expected_type(type_(rules))
  |> infer.check(source)
}

// TODO accept checked source so preparation can reuse its resolved dependencies.
pub fn prepare(
  code: String,
  input: source.Origin,
  rules: List(#(interface.Interface(t, source.Location), Rule)),
) -> evaluation.Evaluation(
  Result(Policy(t, source.Location), String),
  state.Value(source.Location),
  source.Location,
) {
  case source.parse(code, input) {
    Ok(source) -> prepare_source(source, rules)
    Error(reason) -> evaluation.Done(Error(reason))
  }
}

pub fn prepare_source(
  source: #(ir.Expression(meta), meta),
  rules: List(#(interface.Interface(a, meta), Rule)),
) -> evaluation.Evaluation(
  Result(Policy(a, meta), String),
  state.Value(meta),
  meta,
) {
  let outcome = evaluation.await(expression.execute(source, []))
  use returned <- evaluation.map(outcome)
  case returned {
    Ok(value) ->
      case decode_policy(rules, value) {
        Ok(policy) -> Ok(policy)
        Error(reason) -> Error(simple_debug.describe(reason))
      }
    Error(#(reason, _, _, _)) -> Error(simple_debug.describe(reason))
  }
}

pub fn decode_policy(
  rules: List(#(interface.Interface(_, _), Rule)),
  value: state.Value(_),
) {
  use policy, #(interface, rule) <- list.try_fold(rules, dict.new())
  let add = fn(condition) {
    Ok(dict.insert(policy, interface.name, Interface(interface, condition)))
  }
  case rule {
    PolicyField(field) -> {
      use gate <- result.try(cast.field(field, Ok, value))
      add(Gated(gate))
    }
    ByVariant(tag, matching, other) -> {
      use fields <- result.try(cast.as_record(value))
      let matching = option.from_result(dict.get(fields, matching))
      let other = option.from_result(dict.get(fields, other))
      case matching, other {
        None, None -> Ok(policy)
        _, _ -> add(VariantGates(tag, matching, other))
      }
    }
    Unchecked -> add(Unrestricted)
  }
}

/// The decision of running a policy function.
pub type Decision(meta) {
  Pass(state.Value(meta))
  Mock(state.Value(meta))
}

/// What to do after a decision
pub type Action(m, eff) {
  Perform(interface: interface.Interface(eff, m), input: state.Value(m))
  Resume(state.Value(m))
  Failed(state.Debug(m))
  Unavailable
}

/// Apply policy to a block evaluation.
/// Returns another block evaluation.
/// 
/// Note it assumes meta is a source.Location for resolving file paths for file effects.
pub fn apply_policy(
  returned,
  policy: Policy(eff, source.Location),
  cwd: String,
) {
  case returned {
    evaluation.Done(outcome) -> evaluation.Done(outcome)
    evaluation.Conclude(#(reason, meta, env, k) as debug, resume) -> {
      let continue = fn(outcome) {
        case outcome {
          Ok(value) -> {
            use outcome <- evaluation.then(apply_policy(
              evaluation.await(block.resume(value, env, k)),
              policy,
              cwd,
            ))
            apply_policy(resume(outcome), policy, cwd)
          }
          Error(debug) -> apply_policy(resume(Error(debug)), policy, cwd)
        }
      }
      case reason {
        break.UnhandledEffect(label, lift) -> {
          use action <- evaluation.then(decide_host(
            policy,
            label,
            lift,
            meta,
            cwd,
          ))
          case action {
            Perform(_, input) ->
              evaluation.Conclude(
                #(break.UnhandledEffect(label, input), meta, env, state.Empty),
                continue,
              )
            Resume(value) -> continue(Ok(value))
            Failed(debug) -> apply_policy(resume(Error(debug)), policy, cwd)
            Unavailable -> apply_policy(resume(Error(debug)), policy, cwd)
          }
        }
        break.UndefinedReference(_) ->
          evaluation.Conclude(#(reason, meta, env, state.Empty), continue)
        _ -> apply_policy(resume(Error(debug)), policy, cwd)
      }
    }
  }
}

pub fn decide_host(
  policy: Policy(eff, source.Location),
  label: String,
  input: state.Value(source.Location),
  meta: source.Location,
  cwd: String,
) -> evaluation.Evaluation(
  Action(source.Location, eff),
  state.Value(source.Location),
  source.Location,
) {
  let base = source.base(meta.origin, cwd)
  case file_system.resolve_input(base, label, input) {
    Ok(input) -> decide(policy, label, input, meta)
    Error(_) -> evaluation.Done(Resume(v.error(v.String("invalid path"))))
  }
}

pub fn decide(
  policy: Policy(eff, meta),
  label: String,
  input: state.Value(meta),
  meta: meta,
) -> evaluation.Evaluation(Action(meta, eff), state.Value(meta), meta) {
  case dict.get(policy, label) {
    Ok(Interface(interface, Gated(gate))) ->
      apply_gate(gate, interface, input, meta)
    Ok(Interface(interface, VariantGates(tag, matching, other))) -> {
      let selected = case input {
        v.Tagged(name, _) if name == tag -> matching
        v.Tagged(_, _) -> other
        _ -> None
      }
      case selected {
        None -> evaluation.Done(Unavailable)
        Some(gate) -> {
          use action <- evaluation.map(apply_gate(gate, interface, input, meta))
          case input, action {
            v.Tagged(before, _), Perform(_, v.Tagged(after, _))
              if { before == tag } == { after == tag }
            -> action
            _, Perform(..) -> Unavailable
            _, _ -> action
          }
        }
      }
    }
    Ok(Interface(interface, Unrestricted)) ->
      evaluation.Done(Perform(interface, input))

    Error(Nil) -> evaluation.Done(Unavailable)
  }
}

fn apply_gate(gate, interface, input, meta) {
  use returned <- evaluation.map(
    evaluation.await(expression.call(gate, [#(input, meta)])),
  )
  case returned {
    Ok(value) ->
      case decision_from_value(value) {
        Ok(Pass(modified)) -> Perform(interface, modified)
        Ok(Mock(value)) -> Resume(value)
        Error(Nil) ->
          Failed(#(
            break.IncorrectTerm(expected: "Pass/Mock", got: value),
            meta,
            builtin.default([]),
            state.Empty,
          ))
      }
    Error(debug) -> Failed(debug)
  }
}

/// Decode the runtime decision value into Gleam value.
pub fn decision_from_value(
  value: state.Value(meta),
) -> Result(Decision(meta), Nil) {
  case value {
    v.Tagged("Pass", inner) -> Ok(Pass(inner))
    v.Tagged("Mock", inner) -> Ok(Mock(inner))
    _ -> Error(Nil)
  }
}
