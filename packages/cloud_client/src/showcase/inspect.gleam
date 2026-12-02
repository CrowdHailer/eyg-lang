//// What a program will do, found before it runs: its type and every effect it can perform.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/debug
import eyg/analysis/type_/isomorphic as t
import eyg/parser
import gleam/int
import gleam/list
import gleam/option
import gleam/string
import touch_grass/harness/computer
import touch_grass/interface

pub type Effect {
  /// `known` effects are ones the EYG command line can perform.
  Effect(label: String, lift: String, lower: String, known: Bool)
}

pub type Report {
  Report(type_: String, effects: List(Effect), problems: List(String))
}

pub fn inspect(code: String) -> Result(Report, String) {
  case parser.all_from_string(code) {
    Error(reason) ->
      Error(
        parser.format_error(reason, code)
        |> string.split("\n")
        |> list.first
        |> option.from_result
        |> option.unwrap("could not parse"),
      )
    Ok(source) -> {
      // First find which effects are used, then check again with the
      // command line's own types for those effects.
      let used = analyse(source, infer.unpure()).1 |> labels([])
      let known =
        interface.types(computer.effects())
        |> list.filter(fn(entry) { list.contains(used, entry.0) })
      let #(analysis, row, type_) =
        analyse(source, infer.unpure() |> infer.with_effects(known))
      let known_labels = list.map(known, fn(entry) { entry.0 })
      let problems =
        infer.all_errors(analysis)
        |> list.map(fn(e) { debug.render_reason(e.1) })
      let found =
        effects(row, [])
        |> list.map(fn(e) {
          Effect(..e, known: list.contains(known_labels, e.label))
        })
        |> list.sort(fn(a, b) {
          int.compare(position(used, a.label), position(used, b.label))
        })
      Ok(Report(debug.render_type(type_), found, problems))
    }
  }
}

fn analyse(source, context: infer.Context) {
  let assert infer.Done(analysis) = infer.check(context, source)
    as "no references in inspected code"
  let infer.Analysis(bindings:, tree:, ..) = analysis
  let #(_, #(_, type_, _, _)) = tree
  #(
    analysis,
    binding.resolve(context.eff, bindings),
    binding.resolve(type_, bindings),
  )
}

fn position(labels: List(String), label: String) -> Int {
  list.index_fold(labels, 999, fn(found, l, i) {
    case l == label && i < found {
      True -> i
      False -> found
    }
  })
}

fn labels(row, acc) {
  case row {
    t.EffectExtend(label, _, tail) -> labels(tail, [label, ..acc])
    _ -> list.reverse(acc)
  }
}

fn effects(row, acc) {
  case row {
    t.EffectExtend(label, #(lift, lower), tail) ->
      effects(tail, [
        Effect(label, debug.render_type(lift), debug.render_type(lower), False),
        ..acc
      ])
    _ -> list.reverse(acc)
  }
}

/// Every effect the EYG command line can perform, with its types.
pub fn command_line() -> List(Effect) {
  interface.types(computer.effects())
  |> list.map(fn(entry) {
    let #(label, #(lift, lower)) = entry
    Effect(label, debug.render_type(lift), debug.render_type(lower), True)
  })
}
