//// Explain type errors with what to write instead.
////
//// The checker reports two types that are not the same. That is rarely what is wrong,
//// so this looks at the code around the error, for example which function is called, what
//// the branches of the match are and which names are in scope.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/isomorphic as t
import eyg/ir/tree as ir
import eyg/parser/explain.{type Diagnostic, type Label, Diagnostic, Label}
import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import touch_grass/source

/// What a program can use that is not defined in it.
pub type Available {
  Available(
    /// The modules in `@standard` and the names in each of them.
    modules: List(#(String, List(String))),
    /// The name, the type of the value given and the type of the reply.
    effects: List(#(String, #(binding.Mono, binding.Mono))),
  )
}

/// The effects that are allowed in this context.
pub fn effects(context: infer.Context) {
  effect_rows(context.eff)
}

fn effect_rows(eff) {
  case eff {
    t.EffectExtend(label, types, rest) -> [#(label, types), ..effect_rows(rest)]
    _ -> []
  }
}

/// The names in each module of a package that is a record of modules.
pub fn modules(type_: t.Type(a)) -> List(#(String, List(String))) {
  case type_ {
    t.Record(row) ->
      list.filter_map(fields(row).0, fn(field) {
        case field.1 {
          t.Record(row) -> Ok(#(field.0, labels(row)))
          _ -> Error(Nil)
        }
      })
    _ -> []
  }
}

// The program with what is known about every expression.

type At {
  At(
    start: Int,
    end: Int,
    status: Result(Nil, error.Reason),
    type_: binding.Mono,
    scope: infer.Env,
  )
}

type Node =
  ir.Node(At)

type Program {
  Program(
    source: String,
    root: Node,
    available: Available,
    resolve: fn(binding.Mono) -> binding.Mono,
  )
}

/// An expression with an error and all that it is inside of, the closest is first.
type Site {
  Site(reason: error.Reason, node: Node, above: List(Node))
}

pub fn explain(
  analysis: infer.Analysis(source.Location),
  code: String,
  available: Available,
) -> List(Diagnostic) {
  let infer.Analysis(bindings:, tree:, original:) = analysis
  let root = merge(original, tree)
  let resolve = binding.resolve(_, bindings)
  let program = Program(source: code, root:, available:, resolve:)
  sites(root, [], [])
  |> list.reverse
  |> list.map(explain_site(_, program))
  |> list.unique
}

fn merge(original: ir.Node(source.Location), typed) -> Node {
  let #(exp, location) = original
  let #(found, #(status, type_, _effect, scope)) = typed
  let #(start, end) = source.span(location)
  let at = At(start:, end:, status:, type_:, scope:)
  let exp = case exp, found {
    ir.Lambda(label, body), ir.Lambda(_, typed) ->
      ir.Lambda(label, merge(body, typed))
    ir.Apply(func, argument), ir.Apply(typed_func, typed_argument) ->
      ir.Apply(merge(func, typed_func), merge(argument, typed_argument))
    ir.Let(label, value, then), ir.Let(_, typed_value, typed_then) ->
      ir.Let(label, merge(value, typed_value), merge(then, typed_then))
    _, _ -> leaf(exp)
  }
  #(exp, at)
}

fn leaf(exp: ir.Expression(a)) -> ir.Expression(b) {
  case exp {
    ir.Variable(label) -> ir.Variable(label)
    ir.Binary(value) -> ir.Binary(value)
    ir.Integer(value) -> ir.Integer(value)
    ir.String(value) -> ir.String(value)
    ir.Tail -> ir.Tail
    ir.Cons -> ir.Cons
    ir.Empty -> ir.Empty
    ir.Extend(label) -> ir.Extend(label)
    ir.Select(label) -> ir.Select(label)
    ir.Overwrite(label) -> ir.Overwrite(label)
    ir.Tag(label) -> ir.Tag(label)
    ir.Case(label) -> ir.Case(label)
    ir.NoCases -> ir.NoCases
    ir.Perform(label) -> ir.Perform(label)
    ir.Handle(label) -> ir.Handle(label)
    ir.Builtin(identifier) -> ir.Builtin(identifier)
    ir.Reference(reference) -> ir.Reference(reference)
    ir.Vacant | ir.Lambda(..) | ir.Apply(..) | ir.Let(..) -> ir.Vacant
  }
}

fn sites(node: Node, above, found) -> List(Site) {
  let found = case { node.1 }.status {
    Error(reason) -> [Site(reason:, node:, above:), ..found]
    Ok(Nil) -> found
  }
  list.fold(children(node), found, fn(found, child) {
    sites(child, [node, ..above], found)
  })
}

fn children(node: Node) -> List(Node) {
  case node.0 {
    ir.Lambda(_, body) -> [body]
    ir.Apply(func, argument) -> [func, argument]
    ir.Let(_, value, then) -> [value, then]
    _ -> []
  }
}

/// The first expression, in the order of the source, where the function returns a value.
fn find(node: Node, matching: fn(Node) -> Result(a, Nil)) -> Result(a, Nil) {
  case matching(node) {
    Ok(value) -> Ok(value)
    Error(Nil) -> list.find_map(children(node), find(_, matching))
  }
}

fn text(node: Node, program: Program) {
  explain.slice(program.source, { node.1 }.start, { node.1 }.end)
}

fn type_of(node: Node, program: Program) {
  program.resolve({ node.1 }.type_)
}

/// The code of an expression, or a shorter form of it, on one line.
fn brief(node: Node, program: Program) -> String {
  let text = text(node, program)
  case string.length(text) <= 40 && !string.contains(text, "\n"), node.0 {
    True, _ -> text
    False, ir.Lambda(..) -> head_of_function(text) <> "{ ... }"
    False, _ -> "..."
  }
}

/// The parameters and the arrow.
fn head_of_function(text) {
  case string.split_once(text, "->") {
    Ok(#(parameters, _)) -> string.trim(parameters) <> " -> "
    Error(Nil) -> "(_) -> "
  }
}

// What the code with an error was for.

type Form {
  /// `record.label` or one of the names in a pattern
  Field(label: String, record: Node)
  /// The value of a `match`
  Chosen(branches: List(Branch), value: Node)
  /// A branch and the ones after it
  Branches(branch: Branch, others: List(Branch))
  Item(item: Node, rest: Node)
  Update(label: String, record: Node)
  Effect(label: String, value: Node)
  /// The position is of the argument where the error is.
  Call(function: Node, arguments: List(Node), position: Int)
  Other
}

type Branch {
  /// There is no tag for the branch that is for all others.
  Branch(tag: Option(String), at: At, function: Node)
}

fn form(site: Site) -> Form {
  case site.node {
    #(ir.Apply(#(ir.Select(label), _), record), _) -> Field(label, record)
    #(ir.Apply(#(ir.Perform(label), _), value), _) -> Effect(label, value)
    #(ir.Apply(#(ir.Apply(#(ir.Cons, _), item), _), rest), _) ->
      Item(item, rest)
    #(ir.Apply(#(ir.Apply(#(ir.Extend(label), _), _), _), record), _)
    | #(ir.Apply(#(ir.Apply(#(ir.Overwrite(label), _), _), _), record), _) ->
      Update(label, record)
    #(ir.Apply(#(ir.Apply(#(ir.Case(label), at), function), _), others), _) ->
      Branches(Branch(Some(label), at, function), branches(others))
    #(
      ir.Apply(
        #(ir.Apply(#(ir.Apply(#(ir.Case(_), _), _), _), _), _) as all,
        value,
      ),
      _,
    ) -> Chosen(branches(all), value)
    #(ir.Apply(func, argument), _) -> {
      let #(function, before) = called(func, [])
      Call(
        function:,
        arguments: list.flatten([
          before,
          [argument],
          later_arguments(site.node, site.above),
        ]),
        position: list.length(before),
      )
    }
    _ -> Other
  }
}

fn branches(node: Node) -> List(Branch) {
  case node {
    #(ir.Apply(#(ir.Apply(#(ir.Case(label), at), function), _), others), _) -> [
      Branch(Some(label), at, function),
      ..branches(others)
    ]
    #(ir.NoCases, _) -> []
    _ -> [Branch(None, node.1, node)]
  }
}

/// A call is an application for each argument.
fn called(node: Node, arguments) {
  case node {
    #(ir.Apply(#(ir.Select(_), _), _), _) -> #(node, arguments)
    #(ir.Apply(func, argument), _) -> called(func, [argument, ..arguments])
    _ -> #(node, arguments)
  }
}

fn later_arguments(node: Node, above) {
  case above {
    [#(ir.Apply(func, argument), _) as parent, ..above] if func == node -> [
      argument,
      ..later_arguments(parent, above)
    ]
    _ -> []
  }
}

/// The expression that is the value of a body.
fn last(node: Node) -> Node {
  case node.0 {
    ir.Let(_, _, then) -> last(then)
    _ -> node
  }
}

fn value_of(branch: Branch) -> Node {
  case branch.function {
    #(ir.Lambda(_, body), _) -> last(body)
    node -> node
  }
}

// Explain

fn label(node: Node, text) -> Label {
  Label({ node.1 }.start, { node.1 }.end, text)
}

fn error(title, labels) {
  Diagnostic(title, labels, None, [])
}

fn error_with_example(title, labels, example) {
  Diagnostic(title, labels, Some(explain.Write(example)), [])
}

fn explain_site(site: Site, program: Program) -> Diagnostic {
  use <- option.lazy_unwrap(forgot_perform(site, program))
  case site.reason {
    error.MissingVariable(name) -> missing_variable(name, site, program)
    error.MissingBuiltin(name) -> missing_builtin(name, site, program)
    error.MissingReference(_) ->
      error("missing reference, this module or package is not available", [
        label(site.node, "check the name or path"),
      ])
    error.Todo ->
      error("a part of the program is not written", [
        label(site.node, "write an expression here"),
      ])
    error.MissingRow(name) -> missing_row(name, site, program)
    error.Recursive | error.SameTail(..) -> recursive(site, program)
    error.TypeMismatch(..) -> mismatch(site, program)
  }
}

/// `Exec(value)` is a value with a tag, and not an effect.
fn forgot_perform(site: Site, program: Program) {
  case site.node {
    #(ir.Apply(_, #(ir.Apply(#(ir.Tag(name), at), _), _)), _) ->
      case list.key_find(program.available.effects, name) {
        Ok(_) ->
          Some(
            error("an effect starts with `perform`", [
              Label(at.start, at.end, "write `perform " <> name <> "`"),
            ]),
          )
        Error(Nil) -> None
      }
    _ -> None
  }
}

// Names

const not_defined = "a name is used that is not defined"

fn missing_variable(name, site: Site, program: Program) {
  let scope = { { site.node }.1 }.scope
  let here = fn(text) { error(not_defined, [label(site.node, text)]) }
  let write = fn(text) { here("write `" <> text <> "`") }
  use <- bool.guard(
    name == "_",
    here("write `{}` for the empty value, `_` only ignores a value"),
  )
  use <- option.lazy_unwrap(recursion(name, site, program))
  use <- option.lazy_unwrap(defined_elsewhere(name, site, program))
  let modules = modules_in(scope, program)
  let is_builtin = list.key_find(infer.builtins(), name) |> result.is_ok
  let module = list.key_find(program.available.modules, name)
  case is_builtin, module, snippet(name) {
    True, _, _ -> write("!" <> name)
    _, Ok(_), _ -> here("add `let {" <> name <> "} = @standard` at the start")
    _, _, Ok(#(function, code)) -> define(function, code, site)
    _, _, _ ->
      case function_in(name, modules) {
        Ok(found) -> here(from_module(found, scope))
        Error(Nil) ->
          case
            closest(name, list.map(scope, fn(pair) { pair.0 })),
            alias(name)
          {
            Ok(found), _ -> write(found)
            _, Ok(found) -> here(found)
            _, _ -> here("give `" <> name <> "` a value with `let` before this")
          }
      }
  }
}

fn missing_builtin(name, site: Site, program: Program) {
  let scope = { { site.node }.1 }.scope
  let here = fn(text) {
    error("there is no builtin with this name", [label(site.node, text)])
  }
  let write = fn(text) { here("write `" <> text <> "`") }
  let modules = modules_in(scope, program)
  let in_scope = list.key_find(scope, name) |> result.is_ok
  let builtins = list.map(infer.builtins(), fn(builtin) { builtin.0 })
  case in_scope, alias(name), snippet(name) {
    True, _, _ -> {
      let text = case site.above {
        [#(ir.Apply(#(ir.Select(field), _), _), _), ..] -> name <> "." <> field
        _ -> name
      }
      here("write `" <> text <> "`, `!` is only for builtins")
    }
    _, Ok(text), _ -> here(text)
    _, _, Ok(#(function, code)) -> define(function, code, site)
    _, _, _ ->
      case function_in(name, modules), closest(name, builtins) {
        Ok(found), _ ->
          here(from_module(found, scope) <> ", functions have no `!`")
        _, Ok(found) -> write("!" <> found)
        _, _ -> {
          let found = here("use one of these, or define a function with `let`")
          Diagnostic(..found, help: Some(explain.Exists(all_builtins(name))))
        }
      }
  }
}

/// The builtins with types for the same kind of value and the names of the others.
fn all_builtins(name) {
  let #(same, others) =
    list.partition(infer.builtins(), fn(builtin) {
      prefix(builtin.0) == prefix(name) && prefix(name) != Error(Nil)
    })
  let same =
    list.map(same, fn(builtin) {
      let #(type_, _) = binding.instantiate(builtin.1, 0, dict.new())
      "!" <> builtin.0 <> show(type_)
    })
  let others = list.map(others, fn(builtin) { "!" <> builtin.0 })
  list.append(same, [string.join(others, " ")])
  |> string.join("\n")
}

fn prefix(name) {
  string.split_once(name, "_") |> result.map(fn(parts) { parts.0 })
}

fn define(name, code, site: Site) {
  error_with_example(
    "there is no builtin or function for `" <> name <> "`, define it",
    [label(site.node, "this is not defined")],
    code,
  )
}

/// Names in other languages, and what to write.
fn alias(name) {
  let compare = fn(tags) {
    "compare with `match !int_compare(a, b) { ... }`, the branch is " <> tags
  }
  case name {
    "int_mul" | "int_mult" | "int_times" -> Ok("write `!int_multiply`")
    "int_sub" | "int_minus" -> Ok("write `!int_subtract`")
    "int_plus" | "int_sum" -> Ok("write `!int_add`")
    "int_div" | "int_quotient" | "int_floor_divide" ->
      Ok("write `!int_divide`, it returns `Ok(Integer) | Error({})`")
    "string_concat" | "string_add" | "concat" ->
      Ok("write `!string_append(a, b)`, or `string.concat(strings)` for a list")
    "int_eq"
    | "int_equal"
    | "int_equals"
    | "string_eq"
    | "string_equal"
    | "string_equals"
    | "eq"
    | "equals"
    | "is_equal" -> Ok("write `!equal`")
    "int_lt" | "int_less_than" | "lt" | "less_than" -> Ok(compare("`Lt(_)`"))
    "int_gt" | "int_greater_than" | "gt" | "greater_than" ->
      Ok(compare("`Gt(_)`"))
    "int_le" | "int_lte" | "int_leq" | "lte" ->
      Ok(compare("`Lt(_)` or `Eq(_)`"))
    "int_ge" | "int_gte" | "int_geq" | "gte" ->
      Ok(compare("`Gt(_)` or `Eq(_)`"))
    "string_compare" ->
      Ok("use `!binary_compare` on `!string_to_binary` of both")
    "string_to_int"
    | "string_to_integer"
    | "int_of_string"
    | "int_from_string" ->
      Ok("write `!int_parse`, it returns `Ok(Integer) | Error({})`")
    "string_of_int" | "string_from_int" | "integer_to_string" ->
      Ok("write `!int_to_string`")
    _ -> Error(Nil)
  }
}

/// Common functions that have to be written in the program.
fn snippet(name) {
  let name = case name {
    "int_" <> name | "string_" <> name | "list_" <> name | "bool_" <> name ->
      name
    _ -> name
  }
  case name {
    "mod" | "modulo" | "rem" | "remainder" ->
      Ok(#(
        "remainder",
        "let modulo = (a, b) -> {
  match !int_divide(a, b) {
    Ok(quotient) -> { !int_subtract(a, !int_multiply(quotient, b)) }
    Error(_) -> { 0 }
  }
}",
      ))
    "not" | "negate" ->
      Ok(#(
        "not",
        "let not = (condition) -> {
  match condition {
    True(_) -> { False({}) }
    False(_) -> { True({}) }
  }
}",
      ))
    "range" ->
      Ok(#(
        "range",
        "let range = !fix((range, first, last) -> {
  match !int_compare(first, last) {
    Gt(_) -> { [] }
    | (_) -> { [first, ..range(!int_add(first, 1), last)] }
  }
})",
      ))
    "sort" | "sort_by" ->
      Ok(#(
        "sort",
        "let sort = (items, compare) -> {
  let insert = !fix((insert, sorted, item) -> {
    match !list_pop(sorted) {
      Error(_) -> { [item] }
      Ok({head, tail}) -> {
        match compare(item, head) {
          Gt(_) -> { [head, ..insert(tail, item)] }
          | (_) -> { [item, ..sorted] }
        }
      }
    }
  })
  !list_fold(items, [], (item, sorted) -> { insert(sorted, item) })
}",
      ))
    "characters" | "chars" | "graphemes" | "to_list" | "to_graphemes" ->
      Ok(#(
        "characters",
        "let characters = (text) -> {
  let {head, tail} = !string_split(text, \"\")
  [head, ..tail]
}",
      ))
    _ -> Error(Nil)
  }
}

/// The modules that the program took from the standard library.
///
/// When there are none a name can be from any of them.
fn modules_in(scope: infer.Env, program: Program) {
  let used =
    list.filter(program.available.modules, fn(module) {
      case list.key_find(scope, module.0) {
        Ok(t.Record(_)) -> True
        _ -> False
      }
    })
  case used {
    [] -> program.available.modules
    _ -> used
  }
}

/// `list_reverse` and `reverse` are both for `list.reverse`.
fn function_in(name, modules: List(#(String, List(String)))) {
  list.find_map(modules, fn(module) {
    let #(module, functions) = module
    list.find_map(functions, fn(function) {
      case function == name || module <> "_" <> function == name {
        True -> Ok(module <> "." <> function)
        False -> Error(Nil)
      }
    })
  })
}

fn from_module(found, scope: infer.Env) {
  let module = string.split(found, ".") |> list.first |> result.unwrap("")
  case list.key_find(scope, module) {
    Ok(_) -> "write `" <> found <> "`"
    Error(Nil) ->
      "write `"
      <> found
      <> "` and start with `let {"
      <> module
      <> "} = @standard`"
  }
}

fn closest(name, options) {
  let limit = int.min(1, string.length(name) / 3)
  let distances =
    list.filter(options, fn(option) { option != "$" && option != "_" })
    |> list.map(fn(option) { #(distance(name, option), option) })
    |> list.sort(fn(a, b) { int.compare(a.0, b.0) })
  case distances {
    [#(distance, option), ..] if distance <= limit -> Ok(option)
    _ -> Error(Nil)
  }
}

/// How many characters to add, remove or replace.
fn distance(from, to) {
  let to = string.to_graphemes(to)
  let first = list.index_map([" ", ..to], fn(_, index) { index })
  string.to_graphemes(from)
  |> list.fold(first, fn(row, character) {
    let assert [corner, ..above] = row
    let #(_, _, next) =
      list.zip(to, above)
      |> list.fold(#(corner, corner + 1, [corner + 1]), fn(acc, pair) {
        let #(corner, left, next) = acc
        let #(other, above) = pair
        let replace = case other == character {
          True -> corner
          False -> corner + 1
        }
        let value = int.min(replace, int.min(left, above) + 1)
        #(above, value, [value, ..next])
      })
    list.reverse(next)
  })
  |> list.last
  |> result.unwrap(0)
}

/// The name is of the function that it is used in.
fn recursion(name, site: Site, program: Program) -> Option(Diagnostic) {
  use found <- option.map(enclosing(name, site.node, site.above))
  let #(at, function) = found
  let text = text(function, program)
  let head = head_of_function(text)
  let fixed = case head {
    "(" <> parameters -> "!fix((" <> name <> ", " <> parameters <> "{ ... })"
    _ -> "!fix((" <> name <> ", ...) -> { ... })"
  }
  let start = { function.1 }.start
  error("a function can only call itself when it is made with `!fix`", [
    Label(
      start,
      start + string.length(string.trim_end(head)),
      "write `let " <> name <> " = " <> fixed <> "`",
    ),
    ..case at {
      Some(call) -> [label(call, "`" <> name <> "` calls itself here")]
      None -> []
    }
  ])
}

/// The first use, so that all uses in one function have the same error.
fn enclosing(name, node: Node, above: List(Node)) {
  case above {
    [] -> None
    [#(ir.Let(label, value, _), _), ..] if label == name && value == node -> {
      let call =
        find(value, fn(node) {
          case node {
            #(ir.Variable(found), At(status: Error(_), ..)) if found == name ->
              Ok(node)
            _ -> Error(Nil)
          }
        })
      let function =
        find(value, fn(node) {
          case node.0 {
            ir.Lambda(..) -> Ok(node)
            _ -> Error(Nil)
          }
        })
      case function {
        Ok(function) -> Some(#(option.from_result(call), function))
        Error(Nil) -> None
      }
    }
    [parent, ..above] -> enclosing(name, parent, above)
  }
}

/// The name is defined, but later or in another body.
fn defined_elsewhere(name, site: Site, program: Program) -> Option(Diagnostic) {
  let definition =
    find(program.root, fn(node) {
      case node.0 {
        ir.Let(label, _, _) if label == name -> Ok(node)
        _ -> Error(Nil)
      }
    })
  let use_at = { site.node.1 }.start
  case definition {
    Error(Nil) -> None
    Ok(#(_, at)) if at.start > use_at ->
      Some(
        error(
          "a name can only be used after it is defined. Functions that call each other have to be one function, or take the other as an argument",
          [
            label(site.node, "`" <> name <> "` is not defined yet"),
            Label(at.start, at.start + 3, "move this above the first use"),
          ],
        ),
      )
    Ok(#(_, at)) ->
      Some(
        error("a name only exists in the body that it is defined in", [
          label(site.node, "`" <> name <> "` does not exist here"),
          Label(at.start, at.start + 3, "return the value from this body"),
        ]),
      )
  }
}

// Records, tags and effects

type Lacking {
  Lacking(is_union: Bool, is_given: Bool, has: List(String))
}

/// Find the type that does not have the label.
fn lacking(expected, given, label) -> Result(Lacking, Nil) {
  case expected, given {
    t.Record(a), t.Record(b) -> lacking_row(a, b, label, False)
    t.Union(a), t.Union(b) -> lacking_row(a, b, label, True)
    t.List(a), t.List(b) -> lacking(a, b, label)
    t.Fun(a, _, c), t.Fun(b, _, d) ->
      result.lazy_or(lacking(a, b, label), fn() { lacking(c, d, label) })
    _, _ -> Error(Nil)
  }
}

fn lacking_row(a, b, label, is_union) {
  let #(expected, expected_open) = fields(a)
  let #(given, given_open) = fields(b)
  let names = list.map(_, fn(field: #(String, _)) { field.0 })
  case list.key_find(expected, label), list.key_find(given, label) {
    Ok(_), Error(Nil) if !given_open -> Ok(Lacking(is_union, True, names(given)))
    Error(Nil), Ok(_) if !expected_open ->
      Ok(Lacking(is_union, False, names(expected)))
    _, _ ->
      list.find_map(expected, fn(field) {
        use other <- result.try(list.key_find(given, field.0))
        lacking(field.1, other, label)
      })
  }
}

/// The fields of a row and if there can be others.
fn fields(row) {
  case row {
    t.RowExtend(label, type_, rest) -> {
      let #(found, open) = fields(rest)
      #([#(label, type_), ..found], open)
    }
    t.Var(_) -> #([], True)
    _ -> #([], False)
  }
}

fn labels(row) {
  fields(row).0 |> list.map(fn(field) { field.0 })
}

fn names(items, before) {
  let quoted = list.map(items, fn(item) { "`" <> before <> item <> "`" })
  case list.reverse(quoted) {
    [] -> "none"
    [item] -> item
    [last, ..rest] -> string.join(list.reverse(rest), ", ") <> " and " <> last
  }
}

fn missing_row(name, site: Site, program: Program) {
  let found = case site.node {
    #(ir.Apply(func, argument), _) ->
      case type_of(func, program) {
        t.Fun(parameter, _, _) ->
          lacking(parameter, type_of(argument, program), name)
        _ -> Error(Nil)
      }
    _ -> Error(Nil)
  }
  case found, form(site) {
    Ok(Lacking(is_union: False, is_given: True, has:)), Update(..) ->
      error("`..` replaces fields that exist already, it does not add any", [
        label(
          site.node,
          "there is no `"
            <> name
            <> "` in the record, its fields are "
            <> names(has, "")
            <> ". Write a new record with all of the fields",
        ),
      ])
    Ok(Lacking(is_union: False, is_given: True, has:)), _ ->
      no_field(name, has, site, program)
    Ok(Lacking(is_union: True, is_given: False, has:)), Chosen(all, value) ->
      no_branch(name, has, all, value, site, program)
    Ok(Lacking(is_union: True, is_given: True, has:)), Chosen(all, value) ->
      no_tag(name, has, all, value, program)
    Ok(Lacking(is_union:, is_given:, has:)), _ -> {
      let kind = case is_union {
        True -> "tag"
        False -> "field"
      }
      let node = case site.node, is_given {
        #(ir.Apply(_, argument), _), True -> argument
        _, _ -> site.node
      }
      error("the " <> kind <> "s are not the same", [
        label(
          node,
          "there is no `"
            <> name
            <> "`, "
            <> case has {
            [] -> "it is empty"
            _ -> "the " <> kind <> "s are " <> names(has, "")
          },
        ),
      ])
    }
    Error(Nil), _ ->
      case list.key_find(program.available.effects, name) {
        Error(Nil) -> no_effect(name, site, program)
        Ok(_) ->
          error("an effect is used where there can be none", [
            label(site.node, "this performs `" <> name <> "`"),
          ])
      }
  }
}

fn no_effect(name, site: Site, program: Program) {
  let available = list.map(program.available.effects, fn(effect) { effect.0 })
  error(
    "this effect is not available, the effects are " <> names(available, ""),
    [label(site.node, "nothing answers `" <> name <> "`")],
  )
}

fn no_field(name, has, site: Site, program: Program) {
  let title = "a record does not have this field"
  let fields = case has {
    [] -> "it is the empty record"
    _ -> "the fields are " <> names(has, "")
  }
  case pattern(name, site.node) {
    Ok(#(start, end, taken)) -> {
      let wrong = list.filter(taken, fn(pair) { !list.contains(has, pair.0) })
      let unused =
        list.filter(has, fn(field) { list.key_find(taken, field) == Error(Nil) })
      let advice = case list.length(wrong) == list.length(unused) {
        True -> {
          let #(_, renamed) =
            list.fold(taken, #(unused, []), fn(acc, pair) {
              let #(unused, done) = acc
              case list.contains(has, pair.0), unused {
                False, [field, ..unused] -> #(unused, [
                  field <> ": " <> pair.1,
                  ..done
                ])
                _, _ if pair.0 == pair.1 -> #(unused, [pair.0, ..done])
                _, _ -> #(unused, [pair.0 <> ": " <> pair.1, ..done])
              }
            })
          fields
          <> ", write `{"
          <> string.join(list.reverse(renamed), ", ")
          <> "}`"
        }
        False -> fields
      }
      error(title, [Label(start, end, advice)])
    }
    Error(Nil) ->
      case site.node {
        #(ir.Apply(#(ir.Select(_), at), record), _) -> {
          let elsewhere =
            list.filter(program.available.modules, fn(module) {
              list.contains(module.1, name)
            })
          case is_module(type_of(record, program)), snippet(name), elsewhere {
            True, Ok(#(function, code)), _ -> define(function, code, site)
            True, _, [#(module, _), ..] ->
              error(title, [
                Label(
                  at.start,
                  at.end,
                  from_module(module <> "." <> name, { site.node.1 }.scope),
                ),
              ])
            True, _, [] -> error(title, [Label(at.start, at.end, fields)])
            False, _, _ ->
              error(title, [
                Label(at.start, at.end, fields),
                label(record, "this is " <> quote(type_of(record, program))),
              ])
          }
        }
        #(ir.Apply(_, argument), _) ->
          error(title, [
            label(argument, "there is no `" <> name <> "`, " <> fields),
            ..case use_of(name, site.node) {
              Ok(at) -> [Label(at.start, at.end, "it is used here")]
              Error(Nil) -> []
            }
          ])
        _ -> error(title, [label(site.node, fields)])
      }
  }
}

fn is_module(type_) {
  case type_ {
    t.Record(row) ->
      row != t.Empty
      && list.all(fields(row).0, fn(field) {
        case field.1 {
          t.Fun(..) -> True
          _ -> False
        }
      })
    _ -> False
  }
}

fn use_of(name, node: Node) {
  find(node, fn(node) {
    case node {
      #(ir.Select(label), at) if label == name -> Ok(at)
      _ -> Error(Nil)
    }
  })
}

/// All fields that are taken by the pattern with this one.
fn pattern(name, node: Node) {
  find(node, fn(node) {
    let taken = taken(node)
    case list.find(taken, fn(field) { field.0 == name }), list.last(taken) {
      Ok(_), Ok(last) -> {
        let assert [first, ..] = taken
        let pairs = list.map(taken, fn(field) { #(field.0, field.1) })
        Ok(#({ first.2 }.start, { last.2 }.end, pairs))
      }
      _, _ -> Error(Nil)
    }
  })
}

fn taken(node: Node) -> List(#(String, String, At)) {
  case node.0 {
    ir.Let(
      name,
      #(ir.Apply(#(ir.Select(field), at), #(ir.Variable("$"), _)), _),
      then,
    ) -> [#(field, name, at), ..taken(then)]
    _ -> []
  }
}

fn no_branch(
  name,
  has,
  all: List(Branch),
  value: Node,
  site: Site,
  program: Program,
) {
  use <- option.lazy_unwrap(repeated_branch(
    all,
    [],
    "write `" <> name <> "`, it has no branch",
  ))
  let branches = case list.first(all) {
    Ok(Branch(at:, ..)) -> [
      Label(at.start, at.end, "the branches are for " <> names(has, "")),
    ]
    Error(Nil) -> []
  }
  let tags = case type_of(value, program) {
    t.Union(row) -> names(labels(row), "")
    _ -> "`" <> name <> "`"
  }
  error("every tag that the value can have needs a branch", [
    Label(
      { site.node.1 }.start,
      { site.node.1 }.start + 5,
      "add `"
        <> name
        <> "(_) -> { ... }` or end with `| (_) -> { ... }` for all others",
    ),
    ..list.append(branches, [label(value, "this can be " <> tags)])
  ])
}

fn repeated_branch(all: List(Branch), before, advice) {
  case all {
    [] -> None
    [Branch(tag: Some(tag), at:, ..), ..rest] ->
      case list.key_find(before, tag) {
        Ok(first) -> {
          let first: At = first
          Some(
            error("a match has one branch for each tag", [
              Label(at.start, at.end, advice),
              Label(
                first.start,
                first.end,
                "the first branch for `" <> tag <> "`",
              ),
            ]),
          )
        }
        Error(Nil) -> repeated_branch(rest, [#(tag, at), ..before], advice)
      }
    [_, ..rest] -> repeated_branch(rest, before, advice)
  }
}

fn no_tag(name, has, all: List(Branch), value: Node, program: Program) {
  let unused =
    list.filter(has, fn(tag) {
      list.all(all, fn(branch) { branch.tag != Some(tag) })
    })
  let advice = case unused {
    [tag] -> "write `" <> tag <> "`, it has no branch"
    _ -> "remove this, the tags are " <> names(has, "")
  }
  use <- option.lazy_unwrap(repeated_branch(all, [], advice))
  let title = "a branch is for a tag that the value never has"
  case list.find(all, fn(branch) { branch.tag == Some(name) }) {
    Ok(Branch(at:, ..)) ->
      error(title, [
        Label(at.start, at.end, "the tags are " <> names(has, "")),
        label(value, "this is " <> quote(type_of(value, program))),
      ])
    Error(Nil) ->
      error(title, [label(value, "the tags are " <> names(has, ""))])
  }
}

// Types that contain themselves

fn recursive(site: Site, program: Program) {
  let in_handler =
    list.any([site.node, ..site.above], fn(node) {
      case called(node, []) {
        #(#(ir.Handle(_), _), _) -> True
        _ -> False
      }
    })
  case form(site) {
    Call(#(ir.Variable(name), _) as function, arguments, _) ->
      case
        list.any(arguments, fn(argument) { argument.0 == ir.Variable(name) })
      {
        True ->
          error(
            "a function can not be its own argument, `!fix` gives a function itself",
            [
              label(
                function,
                "define it with `let "
                  <> name
                  <> " = !fix(("
                  <> name
                  <> ", ...) -> { ... })` and remove the argument",
              ),
            ],
          )
        False -> contains_itself(site, in_handler, program)
      }
    Call(function, arguments, position) -> {
      let name = text(function, program)
      let argument = at(arguments, position)
      case name, argument {
        "list.fold", Ok(#(ir.Lambda(..), _) as argument)
        | "!list_fold", Ok(#(ir.Lambda(..), _) as argument)
        | "!binary_fold", Ok(#(ir.Lambda(..), _) as argument)
        ->
          error("the parameters are in another order", [
            label(
              argument,
              "`"
                <> name
                <> "` calls this with the item first and then the state, `(item, state) -> { ... }`",
            ),
          ])
        _, _ -> contains_itself(site, in_handler, program)
      }
    }
    Item(item, rest) ->
      error("a list can not be an item of itself", [
        label(item, "this is the list and not an item of it"),
        label(rest, "the list"),
      ])
    _ -> contains_itself(site, in_handler, program)
  }
}

fn contains_itself(site: Site, in_handler, program: Program) {
  let place = case site.node {
    #(ir.Apply(#(ir.Builtin("fix"), at), _), _) ->
      Label(at.start, at.end, "this function uses its own result")
    _ -> label(site.node, "the type of this contains itself")
  }
  case in_handler {
    True ->
      error_with_example(
        "a handler can not be inside of itself, return a function of the state to keep state between effects",
        [place],
        "let run = handle Count((_, resume) -> {
  let next = (count) -> { resume(count)(!int_add(count, 1)) }
  next
}, (_) -> {
  let value = program({})
  let finish = (count) -> { {value, count} }
  finish
})
run(1)",
      )
    False -> {
      let more = case item_for_list(site, program) {
        Ok(labels) -> labels
        Error(Nil) -> [place]
      }
      error(
        "a value can not contain values of its own type, so there are no trees. Keep a flat list of parts that refer to each other by number, or work out the result while reading the input instead of building a tree",
        more,
      )
    }
  }
}

/// One item was given where a list of them is needed.
fn item_for_list(site: Site, program: Program) {
  case form(site) {
    Call(function:, arguments:, position:) -> {
      use argument <- result.try(at(arguments, position))
      case at(parameters(type_of(function, program)), position) {
        Ok(t.List(item)) ->
          case type_of(argument, program) == item {
            True ->
              Ok([label(argument, "this is an item, write `[...]` around it")])
            False -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    }
    _ -> Error(Nil)
  }
}

fn at(items, position) {
  list.drop(items, position) |> list.first
}

/// The types of the arguments of a function.
fn parameters(type_) {
  case type_ {
    t.Fun(parameter, _, returned) -> [parameter, ..parameters(returned)]
    _ -> []
  }
}

// Types that are not the same

const take_tags = "a value with a tag is taken apart with `match`"

fn mismatch(site: Site, program: Program) -> Diagnostic {
  case form(site) {
    Field(_, record) -> field_of(record, site, program)
    Chosen(all, value) -> match_on(all, value, program)
    Branches(branch, others) -> different_branches(branch, others, program)
    Item(item, rest) -> different_items(item, rest, program)
    Update(_, record) ->
      error("`..` takes a record", [
        label(record, "this is " <> quote(type_of(record, program))),
      ])
    Effect(name, value) -> wrong_effect(name, value, site, program)
    Call(function:, arguments:, position:) ->
      wrong_argument(function, arguments, position, program)
    Other -> different(site)
  }
}

fn different(site: Site) {
  let text = case site.reason {
    error.TypeMismatch(expected, given) ->
      "this is " <> quote(given) <> ", " <> quote(expected) <> " is needed"
    _ -> ""
  }
  error("a value has another type than what is needed", [label(site.node, text)])
}

/// `value.field` or `let {field} = value`
fn field_of(record: Node, site: Site, program: Program) {
  // A name in a pattern is a field of the value after it.
  let #(value, names) = case record.0 {
    ir.Variable("$") ->
      case
        list.find_map(site.above, fn(node) {
          case node.0 {
            ir.Let("$", value, then) -> Ok(#(Some(value), taken(then)))
            ir.Lambda("$", body) -> Ok(#(None, taken(body)))
            _ -> Error(Nil)
          }
        })
      {
        Ok(found) -> found
        Error(Nil) -> #(None, [])
      }
    _ -> #(Some(record), [])
  }
  let type_ = type_of(record, program)
  let is = fn(more) {
    let labels = case value {
      Some(value) -> [label(value, "this is " <> quote(type_) <> more)]
      None -> [label(site.node, "this is taken from " <> quote(type_) <> more)]
    }
    let pattern = case names, list.last(names) {
      [first, ..], Ok(last) if value != None -> [
        Label({ first.2 }.start, { last.2 }.end, "only a record has fields"),
      ]
      _, _ -> []
    }
    list.append(labels, pattern)
  }
  let text = case value {
    Some(value) -> brief(value, program)
    None -> "value"
  }
  case type_ {
    t.Union(row) -> {
      let inner =
        list.map(names, fn(name) {
          case name.0 == name.1 {
            True -> name.0
            False -> name.0 <> ": " <> name.1
          }
        })
        |> string.join(", ")
      let inner = case inner {
        "" -> "value"
        _ -> "{" <> inner <> "}"
      }
      error_with_example(take_tags, is(""), match_example(text, row, inner))
    }
    t.List(_) ->
      error_with_example(
        "a list is taken apart with `!list_pop`",
        is(""),
        pop_example(text),
      )
    t.Fun(..) -> error("a function has no fields", is(", call it first"))
    _ -> error("only a record has fields", is(""))
  }
}

fn match_example(value, row, inner) {
  let #(tags, open) = fields(row)
  let branches =
    list.take(tags, 6)
    |> list.index_map(fn(tag, index) {
      let value = case tag.1, index {
        t.Record(t.Empty), _ -> "_"
        t.Record(_), 0 -> inner
        _, _ -> "value"
      }
      "  " <> tag.0 <> "(" <> value <> ") -> { ... }"
    })
  let others = case open || list.length(tags) > 6 {
    True -> ["  | (_) -> { ... }"]
    False -> []
  }
  list.flatten([["match " <> value <> " {"], branches, others, ["}"]])
  |> string.join("\n")
}

fn pop_example(value) {
  "match !list_pop("
  <> value
  <> ") {\n  Ok({head, tail}) -> { ... }\n  Error(_) -> { ... }\n}"
}

fn match_on(all: List(Branch), value: Node, program: Program) {
  let type_ = type_of(value, program)
  let text = brief(value, program)
  let tags =
    list.filter_map(all, fn(branch) { option.to_result(branch.tag, Nil) })
  let is = [label(value, "this is " <> quote(type_))]
  let title = "`match` chooses by the tag of a value"
  case type_ {
    t.Union(_) -> branch_uses(all, value, type_, program)
    t.List(_) ->
      error_with_example(
        "a list is taken apart with `!list_pop`",
        is,
        pop_example(text),
      )
    t.Integer ->
      error_with_example(
        title,
        is,
        "match !int_compare("
          <> text
          <> ", 0) {\n  Gt(_) -> { ... }\n  | (_) -> { ... }\n}",
      )
    t.String | t.Binary ->
      error_with_example(
        title,
        is,
        "match !equal("
          <> text
          <> ", \"...\") {\n  True(_) -> { ... }\n  False(_) -> { ... }\n}",
      )
    t.Record(t.Empty) -> error(title, is)
    t.Record(row) ->
      error_with_example(
        "a record always has all of its fields, so it is not matched",
        is,
        "let {" <> string.join(labels(row), ", ") <> "} = " <> text,
      )
    t.Fun(..) ->
      error(title, [
        label(value, "this is " <> quote(type_) <> ", call it to get a value"),
      ])
    _ -> error(title <> ", here " <> names(tags, ""), is)
  }
}

/// A value has the tags of the branches, but what is in one of them has another type.
fn branch_uses(all: List(Branch), value: Node, type_, program: Program) {
  let row =
    list.fold_right(all, t.Empty, fn(rest, branch) {
      case branch.tag, type_of(branch.function, program) {
        Some(tag), t.Fun(value, _, _) -> t.RowExtend(tag, value, rest)
        _, _ -> t.Var(-1)
      }
    })
  let title = "a branch uses the value as another type"
  let is = label(value, "this is " <> quote(type_))
  let found = difference(t.Union(row), type_, [])
  let other = fn() { error(title, [is]) }
  use #(path, expected, given) <- result_or(found, fn() {
    inside_branches(all, program) |> option.lazy_unwrap(other)
  })
  let tag = list.last(path) |> result.unwrap("")
  let branch = list.find(all, fn(branch) { branch.tag == Some(tag) })
  case branch, result.try(branch, returns_its_value) {
    Ok(branch), Ok(name) -> {
      let here = "`" <> name <> "` is " <> quote(given)
      let others = " and from the other branches it is " <> quote(expected)
      error("all branches of a `match` return the same type", [
        label(value_of(branch), here <> others),
      ])
    }
    Ok(Branch(at:, ..)), _ -> {
      let here = place(path) <> " is " <> quote(given)
      let used = " and this branch uses it as " <> quote(expected)
      error(title, [Label(at.start, at.end, here <> used), is])
    }
    _, _ -> error(title, [is])
  }
}

/// The value is right for the branches, but what they do with it is not.
fn inside_branches(all: List(Branch), program: Program) {
  let conflict =
    list.find_map(all, fn(branch) {
      type_of(branch.function, program)
      |> effect_conflict(branch.function, program)
      |> option.to_result(Nil)
    })
  let returns = fn(branch) { returned(branch, program) }
  case conflict, all {
    Ok(diagnostic), _ -> Some(diagnostic)
    Error(Nil), [first, ..rest] ->
      list.find(rest, fn(branch) {
        difference(returns(first), returns(branch), []) != Error(Nil)
      })
      |> option.from_result
      |> option.map(different_branches(_, [first], program))
    Error(Nil), [] -> None
  }
}

/// The branch is `Error(reason) -> { reason }` or `Error(reason) -> { Error(reason) }`
fn returns_its_value(branch: Branch) {
  case branch.function.0, { value_of(branch) }.0 {
    ir.Lambda(name, _), ir.Variable(found)
    | ir.Lambda(name, _), ir.Apply(#(ir.Tag(_), _), #(ir.Variable(found), _))
      if name == found
    -> Ok(name)
    _, _ -> Error(Nil)
  }
}

fn different_branches(branch: Branch, others: List(Branch), program: Program) {
  let value = value_of(branch)
  let type_ = returned(branch, program)
  let other =
    list.find(others, fn(other) {
      kind(returned(other, program)) != kind(type_)
    })
    |> result.lazy_or(fn() { list.first(others) })
  let labels = case other {
    Ok(other) -> {
      let other_type = returned(other, program)
      case difference(type_, other_type, []) {
        Ok(#([_, ..] as path, here, there)) -> [
          label(value, place(path) <> " is " <> quote(here)),
          label(value_of(other), place(path) <> " is " <> quote(there)),
        ]
        _ -> [
          label(value, "this is " <> quote(type_)),
          label(value_of(other), "this is " <> quote(other_type)),
        ]
      }
    }
    Error(Nil) -> [label(value, "this is " <> quote(type_))]
  }
  error("all branches of a `match` return the same type", labels)
}

fn returned(branch: Branch, program: Program) {
  case type_of(branch.function, program) {
    t.Fun(_, _, returned) -> returned
    other -> other
  }
}

fn different_items(item: Node, rest: Node, program: Program) {
  case rest, type_of(rest, program) {
    #(ir.Apply(#(ir.Apply(#(ir.Cons, _), next), _), _), _), _ ->
      error("all items of a list have the same type", [
        label(next, "this is " <> quote(type_of(next, program))),
        label(item, "this is " <> quote(type_of(item, program))),
      ])
    _, t.List(others) ->
      error("all items of a list have the same type", [
        label(item, "this is " <> quote(type_of(item, program))),
        label(rest, "the items of this are " <> quote(others)),
      ])
    _, t.Record(row) ->
      case fields(row).0 {
        [#("head", _), #("tail", _), ..] ->
          error("`..` takes a list", [
            label(rest, "this is a record, write `.tail` or `[head, ..tail]`"),
          ])
        _ ->
          error("`..` takes a list", [
            label(rest, "this is " <> quote(type_of(rest, program))),
          ])
      }
    _, type_ ->
      error("`..` takes a list", [label(rest, "this is " <> quote(type_))])
  }
}

fn wrong_effect(name, value: Node, site: Site, program: Program) {
  let given = type_of(value, program)
  let effect = list.key_find(program.available.effects, name)
  use #(lift, reply) <- result_or(effect, fn() {
    no_effect(name, site, program)
  })
  case difference(lift, given, []) {
    Ok(found) -> effect_value(name, value, found, program)
    Error(Nil) -> {
      let takes = "`" <> name <> "` takes " <> quote(lift)
      error("the reply of an effect is used as another type", [
        label(site.node, takes <> " and returns " <> quote(reply)),
      ])
    }
  }
}

/// The value given to an effect, or one of its fields, is not what the effect needs.
fn effect_value(name, value: Node, found, program: Program) {
  let #(path, expected, given) = found
  let #(node, start) = case path {
    [field] ->
      case field_value(value, field) {
        Ok(node) -> #(node, "`" <> field <> "`")
        Error(Nil) -> #(value, place(path))
      }
    [] -> #(value, "this")
    _ -> #(value, place(path))
  }
  let more = case node == value && path != [] {
    True -> ""
    False -> conversion(expected, given, brief(node, program))
  }
  error("the value given to an effect has another type", [
    label(node, is_needs(start, given, name, expected) <> more),
  ])
}

fn field_value(record: Node, field) -> Result(Node, Nil) {
  case record.0 {
    ir.Apply(#(ir.Apply(#(ir.Extend(found), _), value), _), rest) ->
      case found == field {
        True -> Ok(value)
        False -> field_value(rest, field)
      }
    _ -> Error(Nil)
  }
}

/// What to write if there is a function from the type a value has to the type that is needed.
fn conversion(needed, given, text) {
  case needed, given {
    t.String, t.Integer -> ", write `!int_to_string(" <> text <> ")`"
    t.Integer, t.String ->
      ", use `!int_parse` and match `Ok(number)` and `Error(_)`"
    t.Binary, t.String -> ", write `!string_to_binary(" <> text <> ")`"
    t.String, t.Binary ->
      ", use `!string_from_binary` and match `Ok(text)` and `Error(_)`"
    _, _ -> ""
  }
}

fn result_or(result, default, then) {
  case result {
    Ok(value) -> then(value)
    Error(Nil) -> default()
  }
}

fn is_needs(start, found, name, expected) {
  start
  <> " is "
  <> quote(found)
  <> ", `"
  <> name
  <> "` needs "
  <> quote(expected)
}

fn wrong_argument(
  function: Node,
  arguments: List(Node),
  position,
  program: Program,
) {
  let name = brief(function, program)
  let type_ = type_of(function, program)
  let parameters = parameters(type_)
  let count = list.length(parameters)
  let assert Ok(argument) = at(arguments, position)
  let given = type_of(argument, program)
  let is_tag = case function.0 {
    ir.Tag(_) -> True
    _ -> False
  }
  let itself = case function.0 {
    ir.Variable(_) -> argument.0 == function.0
    _ -> False
  }
  use <- option.lazy_unwrap(effect_conflict(type_, function, program))
  case at(parameters, position) {
    _ if itself ->
      error("a function made with `!fix` has itself already", [
        label(argument, "remove this from the arguments"),
      ])
    _ if function.0 == ir.Builtin("never") ->
      error("`!never` is only for the reply of an effect that does not return", [
        label(argument, "only `!never(perform Exit(1))` is possible"),
      ])
    Error(Nil) if count == 0 ->
      error("only a function can be called", [
        label(function, "this is " <> quote(type_)),
        label(argument, "and this is an argument for it"),
      ])
    Error(Nil) if count == 1 && is_tag ->
      error("a tag has one value, use a record or a list for more", [
        label(argument, "remove this"),
      ])
    Error(Nil) ->
      error("a function is called with too many arguments", [
        label(
          argument,
          "remove this, `" <> name <> "` takes " <> arguments_count(count),
        ),
        label(function, "this is " <> quote(type_)),
      ])
    Ok(parameter) ->
      case reordered(parameters, arguments, program) {
        Ok(order) ->
          error("the arguments are in another order", [
            label(
              function,
              "write `"
                <> name
                <> "("
                <> string.join(list.map(order, brief(_, program)), ", ")
                <> ")`",
            ),
          ])
        Error(Nil) ->
          argument_type(argument, given, parameter, function, name, program)
      }
  }
}

fn arguments_count(count) {
  case count {
    1 -> "1 argument"
    _ -> int.to_string(count) <> " arguments"
  }
}

/// The function performs an effect with another type than it has.
fn effect_conflict(type_, function: Node, program: Program) {
  list.find_map(performs(type_), fn(effect) {
    let #(name, #(lift, reply)) = effect
    use real <- result.try(list.key_find(program.available.effects, name))
    let given = difference(real.0, lift, [])
    case given, difference(reply, real.1, []) {
      Ok(found), _ -> Ok(wrong_lift(name, found, real.0, function, program))
      _, Ok(found) -> Ok(wrong_reply(name, found, function, program))
      _, _ -> Error(Nil)
    }
  })
  |> option.from_result
}

fn wrong_lift(name, found, lift, function: Node, program: Program) {
  let value = fn(node: Node) {
    case node.0 {
      ir.Apply(#(ir.Perform(used), _), value) if used == name ->
        difference(lift, type_of(value, program), [])
        |> result.map(fn(found) { #(value, found) })
      _ -> Error(Nil)
    }
  }
  case
    result.lazy_or(find(function, value), fn() { find(program.root, value) })
  {
    Ok(#(value, found)) -> effect_value(name, value, found, program)
    Error(Nil) -> {
      let #(path, expected, used) = found
      used_as(name, path, used, "needs", expected, function, program)
    }
  }
}

fn wrong_reply(name, found, function: Node, program: Program) {
  let #(path, used, returned) = found
  case returned {
    t.Never ->
      error("an effect that does not return has no value", [
        label(
          performed(name, function, program),
          "write `!never(perform " <> name <> "(...))`, this can be any type",
        ),
      ])
    _ -> used_as(name, path, used, "returns", returned, function, program)
  }
}

fn used_as(name, path, used, verb, real, function: Node, program: Program) {
  let start = case path {
    [] -> "this"
    _ -> place(path)
  }
  let used = start <> " is used as " <> quote(used)
  let real = ", `" <> name <> "` " <> verb <> " " <> quote(real)
  error("an effect is used with another type than it has", [
    label(performed(name, function, program), used <> real),
  ])
}

fn performed(name, function: Node, program: Program) {
  let matching = fn(node: Node) {
    case node.0 {
      ir.Perform(found) if found == name -> Ok(node)
      _ -> Error(Nil)
    }
  }
  find(function, matching)
  |> result.lazy_or(fn() { find(program.root, matching) })
  |> result.unwrap(function)
}

fn performs(type_) {
  case type_ {
    t.Fun(_, effects, returned) ->
      list.append(effect_rows(effects), performs(returned))
    _ -> []
  }
}

/// The arguments in the order of the types that the function needs.
fn reordered(parameters, arguments: List(Node), program: Program) {
  let given =
    list.map(arguments, fn(node) { #(kind(type_of(node, program)), node) })
  let wanted = list.map(parameters, kind)
  let #(others, order) =
    list.fold(wanted, #(given, []), fn(acc, wanted) {
      let #(given, order) = acc
      case list.key_pop(given, wanted) {
        Ok(#(node, given)) if wanted != "any" -> #(given, [Ok(node), ..order])
        _ -> #(given, [Error(wanted), ..order])
      }
    })
  // What is left is for the parameters that can have any type.
  let #(others, order) =
    list.fold(list.reverse(order), #(others, []), fn(acc, found) {
      case found, acc.0 {
        Error("any"), [#(_, node), ..others] -> #(others, [Ok(node), ..acc.1])
        _, _ -> #(acc.0, [found, ..acc.1])
      }
    })
  case others, result.all(list.reverse(order)) {
    [], Ok(order) if order != arguments -> Ok(order)
    _, _ -> Error(Nil)
  }
}

/// The outside of a type, variables are all different from others.
fn kind(type_) {
  case type_ {
    t.Integer -> "Integer"
    t.String -> "String"
    t.Binary -> "Binary"
    t.List(_) -> "List"
    t.Record(_) -> "Record"
    t.Union(_) -> "Union"
    t.Fun(..) -> "Function"
    t.Var(_) -> "any"
    _ -> "other"
  }
}

fn fits(a, b) {
  a == b || a == "any" || b == "any"
}

const wrong_argument_title =
  "an argument has another type than the function needs"

fn argument_type(argument, given, parameter, function, name, program: Program) {
  let text = brief(argument, program)
  let takes = label(function, "this is " <> quote(type_of(function, program)))
  let this = fn(more) {
    label(
      argument,
      "this is "
        <> quote(given)
        <> ", `"
        <> name
        <> "` needs "
        <> quote(parameter)
        <> more,
    )
  }
  let convert = fn(more) { error(wrong_argument_title, [this(more), takes]) }
  case parameter, given {
    t.Union(_), t.Union(_) -> in_part(argument, given, parameter, name, takes)
    _, t.Union(row) ->
      error_with_example(
        take_tags,
        [this("")],
        match_example(text, row, "value"),
      )
    t.String, t.Integer
    | t.Integer, t.String
    | t.Binary, t.String
    | t.String, t.Binary
    -> convert(conversion(parameter, given, text))
    t.List(_), t.Record(row) ->
      case labels(row) {
        ["head", "tail"] | ["tail", "head"] ->
          convert(
            ", write `let {head, tail} = "
            <> text
            <> "` and use `[head, ..tail]`",
          )
        _ -> convert("")
      }
    _, t.Fun(..) ->
      case parameter, called(argument, []) {
        t.Fun(..), _ ->
          function_argument(argument, given, parameter, name, takes)
        _, #(function, [_, ..] as arguments) -> {
          let count = list.length(parameters(type_of(function, program)))
          error("a function is called with too few arguments", [
            label(
              argument,
              "`"
                <> brief(function, program)
                <> "` takes "
                <> arguments_count(count)
                <> " and this has "
                <> int.to_string(list.length(arguments)),
            ),
            label(function, "this is " <> quote(type_of(function, program))),
          ])
        }
        _, _ -> convert(", call it to get a value")
      }
    _, _ -> in_part(argument, given, parameter, name, takes)
  }
}

/// Say which part of the types is different.
fn in_part(argument, given, parameter, name, takes) {
  let text = case difference(parameter, given, []) {
    Ok(#([], expected, found)) -> is_needs("this", found, name, expected)
    Ok(#(path, expected, found)) -> is_needs(place(path), found, name, expected)
    Error(Nil) -> is_needs("this", given, name, parameter)
  }
  error(wrong_argument_title, [label(argument, text), takes])
}

/// A function was given and it can not be called in the way that it will be.
fn function_argument(argument, given, parameter, name, takes) {
  let #(wanted, _) = signature(parameter, [])
  let #(has, _) = signature(given, [])
  let swapped = case list.map(wanted, kind), list.map(has, kind) {
    [a, b], [c, d] -> !{ fits(a, c) && fits(b, d) } && fits(a, d) && fits(b, c)
    _, _ -> False
  }
  let calls = "`" <> name <> "` calls this with "
  case swapped, int.compare(list.length(has), list.length(wanted)) {
    True, _ -> {
      let types = string.join(list.map(wanted, show), ", ")
      error("the parameters are in another order", [
        label(argument, calls <> "`(" <> types <> ")`"),
      ])
    }
    _, order.Gt -> {
      let count = arguments_count(list.length(wanted))
      let takes = ", it takes " <> int.to_string(list.length(has))
      error("a function takes more arguments than it is given", [
        label(argument, calls <> count <> takes),
      ])
    }
    _, _ -> called_as(argument, given, parameter, name, takes)
  }
}

/// The caller decides the arguments of a function, and the function what it returns.
fn called_as(argument, given, parameter, name, takes) {
  case difference(parameter, given, []) {
    Ok(#(path, expected, found)) if name == "!fix" ->
      error("a recursive function calls itself with another type", [
        label(
          argument,
          place(path)
            <> " is "
            <> quote(found)
            <> " in one place and "
            <> quote(expected)
            <> " in another",
        ),
      ])
    Ok(#(path, expected, found)) ->
      case list.last(path) {
        Ok("argument " <> _) ->
          error(wrong_argument_title, [
            label(
              argument,
              place(path)
                <> " is used as "
                <> quote(found)
                <> ", `"
                <> name
                <> "` gives it "
                <> quote(expected),
            ),
            takes,
          ])
        _ -> in_part(argument, given, parameter, name, takes)
      }
    Error(Nil) -> in_part(argument, given, parameter, name, takes)
  }
}

/// The first part that is different and how to get to it, the closest is first.
fn difference(expected, given, path) {
  case expected, given {
    t.Var(_), _ | _, t.Var(_) -> Error(Nil)
    t.Record(a), t.Record(b) | t.Union(a), t.Union(b) ->
      fields(a).0
      |> list.find_map(fn(field) {
        use other <- result.try(list.key_find(fields(b).0, field.0))
        difference(field.1, other, [field.0, ..path])
      })
    t.List(a), t.List(b) -> difference(a, b, ["an item", ..path])
    t.Fun(..), t.Fun(..) -> {
      let #(a, c) = signature(expected, [])
      let #(b, d) = signature(given, [])
      let argument =
        list.zip(a, b)
        |> list.index_map(fn(pair, index) { #(pair, index + 1) })
        |> list.find_map(fn(entry) {
          let #(#(a, b), index) = entry
          difference(a, b, ["argument " <> int.to_string(index), ..path])
        })
      case argument {
        Ok(found) -> Ok(found)
        Error(Nil) -> difference(c, d, ["the returned value", ..path])
      }
    }
    _, _ ->
      case kind(expected) == kind(given) {
        True -> Error(Nil)
        False -> Ok(#(path, expected, given))
      }
  }
}

/// `"name" of an item of argument 1`
fn place(path) {
  list.map(path, fn(part) {
    case string.contains(part, " ") {
      True -> part
      False -> "`" <> part <> "`"
    }
  })
  |> string.join(" of ")
}

// Types

fn quote(type_) {
  "`" <> show(type_) <> "`"
}

/// A type as it is written in the documentation, without effects and cut when it is long.
pub fn show(type_: binding.Mono) -> String {
  let variables = variables(type_, []) |> list.reverse
  let names =
    list.index_map(variables, fn(variable, index) {
      let name = string.slice("abcdefghijklmnopqrstuvwxyz", index, 1)
      #(variable, name)
    })
  shorter(type_, names, [6, 4, 3, 2])
}

fn shorter(type_, names, depths) {
  case depths {
    [] -> show_to(type_, names, 2)
    [depth, ..depths] -> {
      let text = show_to(type_, names, depth)
      case string.length(text) > 120 && depths != [] {
        True -> shorter(type_, names, depths)
        False -> text
      }
    }
  }
}

fn show_to(type_, names, depth) -> String {
  let inner = show_to(_, names, depth - 1)
  case type_ {
    t.Var(i) ->
      case list.key_find(names, i) {
        Ok(name) if name != "" -> name
        _ -> "_"
      }
    t.Integer -> "Integer"
    t.Binary -> "Binary"
    t.String -> "String"
    t.Never -> "Never"
    t.Record(t.Empty) -> "{}"
    t.List(_) | t.Record(_) | t.Union(_) | t.Fun(..) if depth <= 0 -> "..."
    t.List(item) -> "List(" <> inner(item) <> ")"
    t.Record(row) -> {
      let #(found, open) = fields(row)
      let shown =
        list.map(found, fn(field) { field.0 <> ": " <> inner(field.1) })
      let more = case open {
        True -> [".."]
        False -> []
      }
      "{" <> string.join(list.append(shown, more), ", ") <> "}"
    }
    t.Union(row) -> {
      let #(found, open) = fields(row)
      let shown =
        list.map(found, fn(field) { field.0 <> "(" <> inner(field.1) <> ")" })
      let more = case open {
        True -> [".."]
        False -> []
      }
      string.join(list.append(shown, more), " | ")
    }
    t.Fun(..) -> {
      let #(parameters, returned) = signature(type_, [])
      "("
      <> string.join(list.map(parameters, inner), ", ")
      <> ") -> "
      <> inner(returned)
    }
    t.Promise(value) -> "Promise(" <> inner(value) <> ")"
    _ -> "..."
  }
}

fn signature(type_, parameters) {
  case type_ {
    t.Fun(parameter, _, returned) ->
      signature(returned, [parameter, ..parameters])
    _ -> #(list.reverse(parameters), type_)
  }
}

/// Every variable once, the last one is first.
fn variables(type_, found) {
  case type_ {
    t.Var(i) ->
      case list.contains(found, i) {
        True -> found
        False -> [i, ..found]
      }
    t.List(inner) | t.Promise(inner) -> variables(inner, found)
    t.Record(row) | t.Union(row) ->
      list.fold(fields(row).0, found, fn(found, field) {
        variables(field.1, found)
      })
    t.Fun(parameter, _, returned) ->
      variables(returned, variables(parameter, found))
    _ -> found
  }
}
