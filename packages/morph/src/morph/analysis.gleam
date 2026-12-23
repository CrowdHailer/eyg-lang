import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/binding/unify
import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/dict.{type Dict}
import gleam/io
import gleam/list
import gleam/result
import gleam/string
import morph/editable as e
import morph/projection
import multiformats/cid/v1

pub type References =
  Dict(v1.Cid, binding.Poly)

pub type Release {
  Release(package: String, version: Int, module: v1.Cid)
}

pub type Index =
  List(Release)

pub type Context {
  Context(
    bindings: Dict(Int, binding.Binding),
    scope: List(#(String, binding.Poly)),
    effects: List(#(String, #(binding.Mono, binding.Mono))),
    // TODO remove
    references: References,
    index: Index,
  )
}

pub type Analysis {

  Analysis(
    bindings: Dict(Int, binding.Binding),
    inferred: List(
      #(
        List(Int),
        #(
          Result(Nil, error.Reason),
          binding.Mono,
          binding.Mono,
          List(#(String, binding.Poly)),
        ),
      ),
    ),
    context: Context,
  )
}

pub fn context() {
  Context(dict.new(), [], [], dict.new(), [])
}

pub fn within_environment(runtime_env, meta) {
  let #(bindings, scope) = env_to_tenv(runtime_env, meta)
  Context(bindings, scope, [], dict.new(), [])
}

pub fn with_references(context, references) {
  Context(..context, references: references)
}

pub fn with_effects(context, effects) {
  Context(..context, effects: effects)
}

pub fn with_index(context, index) {
  Context(..context, index: index)
}

/// Infer a runtime binding like a `let`: use fresh variables while building
/// the value, then generalise once at the enclosing REPL level.
pub fn value_to_type(value, bindings, meta: t) {
  let #(type_, bindings) = value_instance(value, bindings, meta, 1)
  #(infer.generalise(type_, 0, bindings), bindings)
}

fn value_instance(value, bindings, meta, level) {
  case value {
    v.Closure(param, body, captured) -> {
      // Check the lambda against its free variables' types. Rebuilding captured
      // values as source would expand entire lists and their closures here.
      // TODO remove this filter if check capture is properly filtered.
      let scope =
        ir.free_variables(body, [param])
        |> list.filter_map(fn(name) {
          use value <- result.map(list.key_find(captured, name))
          #(name, value)
        })
      let #(local, env) = env_to_tenv(scope, meta)
      let context = infer.Context(..infer.pure(), bindings: local, env:)
      let lambda = #(ir.Lambda(param, body), meta)
      let analysis = infer.check_with_references(context, dict.new(), lambda)
      infer.instantiate_open(infer.poly_type(analysis), level, bindings)
    }
    v.Binary(_) -> #(t.Binary, bindings)
    v.Integer(_) -> #(t.Integer, bindings)
    v.String(_) -> #(t.String, bindings)
    v.LinkedList([]) -> {
      let #(var, bindings) = binding.mono(level, bindings)
      #(t.List(var), bindings)
    }
    v.LinkedList([item, ..]) -> {
      let #(item_type, bindings) = value_instance(item, bindings, meta, level)
      #(t.List(item_type), bindings)
    }
    v.Record(fields) -> {
      let fields = dict.to_list(fields)
      let #(bindings, fields) =
        list.map_fold(fields, bindings, fn(bindings, field) {
          let #(label, value) = field
          let #(type_, bindings) = value_instance(value, bindings, meta, level)
          #(bindings, #(label, type_))
        })
      let rows =
        list.fold_right(fields, t.Empty, fn(rest, field) {
          let #(label, type_) = field
          t.RowExtend(label, type_, rest)
        })
      #(t.Record(rows), bindings)
    }
    v.Tagged(label, value) -> {
      let #(type_, bindings) = value_instance(value, bindings, meta, level)
      let #(var, bindings) = binding.mono(level, bindings)

      #(t.Union(t.RowExtend(label, type_, var)), bindings)
    }
    v.Partial(switch, args) ->
      case switch_poly(switch) {
        Ok(scheme) -> {
          let initial = infer.instantiate_open(scheme, level, bindings)
          list.fold(args, initial, fn(acc, arg) {
            let #(func, bindings) = acc
            let #(arg, bindings) = value_instance(arg, bindings, meta, level)
            let #(ret, bindings) = binding.mono(level, bindings)
            let #(eff, bindings) = binding.mono(level, bindings)
            let applied = t.Fun(arg, eff, ret)
            let bindings = case
              unify.unify_with_bindings(applied, func, level, bindings)
            {
              Ok(bindings) -> bindings
              Error(#(_reason, bindings)) -> bindings
            }
            #(ret, bindings)
          })
        }
        Error(Nil) -> panic as "where did this builtin come from"
      }
  }
}

fn switch_poly(switch: v.Switch(_)) {
  case switch {
    v.Cons -> Ok(infer.cons())
    v.Extend(label:) -> Ok(infer.extend(label))
    v.Overwrite(label:) -> Ok(infer.overwrite(label))
    v.Select(label:) -> Ok(infer.select(label))
    v.Tag(label:) -> Ok(infer.tag(label))
    v.Match(label:) -> Ok(infer.case_(label))
    v.NoCases -> Ok(infer.nocases())
    v.Perform(label:) -> Ok(infer.perform(label))
    v.Handle(label:) -> Ok(infer.handle(label))
    v.Resume(_) -> {
      io.println(string.inspect(switch))
      panic as "These value cannot be cast to a type, they should not occur in the standard editable programs"
    }
    // The interpreter passes `fixed(builder)` as the self reference of !fix.
    v.Builtin("fixed") -> Ok(infer.fix())
    v.Builtin(identifier:) -> list.key_find(infer.builtins(), identifier)
  }
}

pub fn env_to_tenv(scope, meta) {
  let bindings = dict.new()

  list.map_fold(scope, bindings, fn(bindings, pair) {
    let #(var, value) = pair
    let #(type_, bindings) = value_to_type(value, bindings, meta)
    #(bindings, #(var, type_))
  })
}

/// Check a new REPL block against the values from the last successful block.
pub fn repl_context(scope, meta) -> infer.Context {
  let #(bindings, env) = env_to_tenv(scope, meta)
  infer.Context(..infer.pure(), env:, level: 0, bindings:)
}

pub fn scope_vars(projection: projection.Projection, analysis) {
  env_at(analysis, projection.path_to_zoom(projection.1, []))
}

pub fn do_analyse(editable, context) -> Analysis {
  let Context(bindings, scope, effects, ..) = context
  let eff =
    effects
    |> list.fold(t.Empty, fn(acc, new) {
      let #(label, #(lift, reply)) = new
      t.EffectExtend(label, #(lift, reply), acc)
    })

  let source = e.to_annotated(editable, [])
  let icontext = infer.Context(..infer.pure(), level: 0, bindings:)
  let icontext = infer.Context(..icontext, env: scope, eff:)
  let infer.Analysis(bindings:, tree:, original: _) =
    infer.check_with_references(icontext, context.references, source)
  let types = ir.get_annotation(tree)
  let paths = ir.get_annotation(e.to_annotated(editable, []))
  Analysis(bindings, list.zip(paths, types), context)
}

// pub fn print(analysis) {
//   let #(bindings, pairs) = analysis
//   list.map(pairs, fn(pair) {
//     let #(rev, #(result, type_, _eff, _scope)) = pair
//     let path = list.reverse(rev)
//     let path = "[" <> string.join(list.map(path, int.to_string), ",") <> "]"
//     let t = case result {
//       Ok(Nil) -> debug.mono(binding.resolve(type_, bindings))
//       Error(reason) -> debug.reason(reason)
//     }
//     path <> " " <> t
//   })
//   |> list.map(io.println)
// }

fn env_at(analysis, path) {
  let Analysis(inferred:, ..) = analysis
  case list.key_find(inferred, list.reverse(path)) {
    Ok(#(_result, _type, _eff, env)) -> env
    Error(Nil) -> {
      echo #("didn't find env", path)
      // let Context(bindings, tenv, ..) = root_env
      // tenv
      []
    }
  }
}

pub fn do_type_at(analysis, projection: #(_, _)) {
  let Analysis(bindings:, inferred:, ..) = analysis
  let path = projection.path(projection)
  // tests to remove this
  // echopath
  // echoinferred |> list.map(fn(x: #(_, #(_, _, _, _))) { #(x.0, { x.1 }.1) })
  // TODO a shared info at would be a useful utility to ensure path reversing done correctly
  case list.key_find(inferred, list.reverse(path)) {
    Ok(#(_result, type_, _eff, _env)) -> Ok(binding.resolve(type_, bindings))
    Error(Nil) -> {
      echo #("didn't find type", path)
      Error(Nil)
    }
  }
}

fn do_count_args(type_, acc) {
  case type_ {
    t.Fun(_, _, return) -> do_count_args(return, acc + 1)
    _ -> acc
  }
}

pub fn count_args(projection, analysis) {
  case do_type_at(analysis, projection) {
    Ok(t.Fun(_, _, return)) -> Ok(do_count_args(return, 1))
    _ -> Error(Nil)
  }
}

pub fn type_fields(projection, analysis) {
  case do_type_at(analysis, projection) {
    Ok(t.Record(row_type)) -> rows(row_type)
    _ -> []
  }
}

pub fn type_variants(projection, analysis) {
  case do_type_at(analysis, projection) {
    Ok(t.Union(row_type)) -> rows(row_type)
    _ -> []
  }
}

// TODO move to type
pub fn rows(t) {
  do_rows(t, [])
}

fn do_rows(t, acc) {
  case t {
    t.RowExtend(label, value, rest) -> do_rows(rest, [#(label, value), ..acc])
    _ -> list.reverse(acc)
  }
}

pub fn type_errors(analysis) {
  let Analysis(inferred:, ..) = analysis
  list.filter_map(inferred, fn(r) {
    let #(rev, #(r, _, _, _)) = r
    case r {
      Ok(_) -> Error(Nil)
      Error(reason) -> Ok(#(rev, reason))
    }
  })
  |> list.map(fn(pair) {
    let #(path, reason) = pair
    #(path, reason)
  })
}
