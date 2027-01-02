//// Explain why a program does not parse, in terms of what was most likely meant.
////
//// The parser only knows the token that it can not use. The rules in this module look at the
//// tokens around it, most of them are for the syntax of another language.
//// Each rule says what is always true in EYG, points at the places involved and says what to
//// write there. If there is one way to correct the program the rule also gives the edits.

import eyg/parser/debug
import eyg/parser/lexer
import eyg/parser/location
import eyg/parser/parser
import eyg/parser/token as t
import gleam/bit_array
import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub type Diagnostic {
  Diagnostic(
    /// What to do in every program, the same for each mistake of this kind.
    title: String,
    /// What to do in this program, the first label is where the mistake is.
    labels: List(Label),
    help: Option(Help),
    /// Edits in order that correct the mistake, empty if that needs a decision.
    edits: List(Edit),
  )
}

pub type Help {
  /// The correct form, using names from the program.
  Write(code: String)
  /// What can be used in place of something that does not exist, one on each line.
  Exists(names: String)
}

pub type Label {
  Label(start: Int, end: Int, text: String)
}

/// Replace the source between two positions.
pub type Edit {
  Edit(start: Int, end: Int, text: String)
}

/// A token that is not whitespace or a comment.
type Tok {
  Tok(
    token: t.Token,
    start: Int,
    end: Int,
    /// The spaces before the line that the token is on.
    indent: Int,
    starts_line: Bool,
  )
}

type Place {
  Place(
    source: String,
    tokens: List(Tok),
    /// The tokens before the error, the nearest is first.
    before: List(Tok),
    /// The token that could not be used and all after it.
    at: List(Tok),
    /// The bracket that is open at this place.
    open: Option(Open),
  )
}

type Open {
  Open(
    kind: Kind,
    bracket: Tok,
    /// The tokens before the bracket, the nearest is first.
    before: List(Tok),
    /// The tokens from the bracket to the error, in order.
    inside: List(Tok),
  )
}

type Kind {
  /// The body of a function or branch.
  Body
  /// The branches of a match.
  Branches(start: Tok, subject: List(Tok))
  Record
  /// The fields that a pattern takes from a record.
  Fields
  Items
  /// Square brackets after a value.
  Index
  Arguments
  /// The parameters of a function, or brackets that group.
  Parameters
  /// The value of a tag at the start of a branch.
  Value(tag: Tok)
}

pub fn explain(reason: parser.Reason, source: String) -> Diagnostic {
  let place = find_place(reason, source)
  let rules = [
    escaped_source,
    escape,
    unterminated,
    capital_in_name,
    capital_name,
    tag_colon,
    package_path,
    grouped_record,
    separator,
    quotes,
    comment,
    leading_word,
    if_else,
    fat_arrow,
    bare_parameter,
    named_function,
    dot,
    missing_braces,
    line_start,
    missing_brackets,
    extra_bracket,
    operator,
    value_branches,
    list_branches,
    record_branch,
    default_branch,
    bar_between,
    tag_branch,
    nested_pattern,
    record_pattern,
    annotation,
    function_binding,
    list_pattern,
    empty_call,
    keyword_name,
    index,
    spread_dots,
    spread_position,
    tag_argument,
    group,
    missing_arrow,
    record_body,
    braces_group,
    unnamed_fields,
    builtin,
    effect,
    handler,
    missing_comma,
    ends_with_binding,
    unused_expression,
  ]
  case list.find_map(rules, fn(rule) { rule(place) }) {
    Ok(diagnostic) -> diagnostic
    Error(Nil) -> other(reason, place)
  }
}

// Find where the error is

fn find_place(reason, source) {
  let size = location.byte_size(source)
  let tokens = tokens(source)
  let position = case reason {
    parser.UnexpectEnd -> size
    parser.UnclosedFunctionBody(open_at:) -> end_of_body(tokens, open_at, size)
    parser.UnexpectedToken(position:, ..)
    | parser.MissingEquals(position:)
    | parser.MissingArrow(position:)
    | parser.ExpectedEffectName(position:, ..)
    | parser.ExpectedBuiltinName(position:)
    | parser.InvalidCidReference(position:)
    | parser.InvalidReleaseVersion(position:)
    | parser.InvalidImportPath(position:)
    | parser.TrailingTokens(position:, ..)
    | parser.InvalidCharacter(position:, ..)
    | parser.UnterminatedStringLiteral(position:)
    | parser.InvalidEscapeSequence(position:, ..)
    | parser.IntegerLiteralOutOfRange(position:, ..) -> position
  }
  let #(before, at) =
    list.split_while(tokens, fn(tok: Tok) { tok.start < position })
  let before = list.reverse(before)
  Place(source:, tokens:, before:, at:, open: enclosing(before))
}

fn tokens(source) {
  let all = lexer.lex(source)
  let size = location.byte_size(source)
  let ends = list.drop(all, 1) |> list.map(fn(next) { next.1 })
  let #(_, _, tokens) =
    list.zip(all, list.append(ends, [size]))
    |> list.fold(#(0, True, []), fn(acc, entry) {
      let #(indent, starts_line, tokens) = acc
      let #(#(token, start), end) = entry
      case token {
        t.Comment(_) -> acc
        t.Whitespace(space) ->
          case string.split(space, "\n") |> list.reverse {
            [last, _, ..] -> #(string.length(last), True, tokens)
            _ if start == 0 -> #(string.length(space), True, tokens)
            _ -> acc
          }
        _ -> {
          let tok = Tok(token:, start:, end:, indent:, starts_line:)
          #(indent, False, [tok, ..tokens])
        }
      }
    })
  list.reverse(tokens)
}

/// The parser only says where a body starts, find the token after its expression.
fn end_of_body(tokens, open_at, size) {
  let body = list.drop_while(tokens, fn(tok: Tok) { tok.start <= open_at })
  case expression(body) {
    Ok(#(_, [next, ..])) -> next.start
    _ -> size
  }
}

/// The tokens of an expression and the rest.
fn expression(tokens: List(Tok)) -> Result(#(List(Tok), List(Tok)), Nil) {
  use #(_, rest) <- result.map(parse(tokens))
  let size = list.length(tokens) - list.length(rest)
  list.split(tokens, size)
}

fn parse(tokens: List(Tok)) {
  list.map(tokens, fn(tok) { #(tok.token, tok.start) })
  |> parser.expression
  |> result.replace_error(Nil)
}

/// The nearest bracket that is open after these tokens.
fn enclosing(before) {
  do_enclosing(before, 0, [])
}

fn do_enclosing(before: List(Tok), depth, inside) {
  case before {
    [] -> None
    [tok, ..rest] -> {
      let inside = [tok, ..inside]
      case is_closer(tok), is_opener(tok) {
        True, _ -> do_enclosing(rest, depth + 1, inside)
        _, True if depth > 0 -> do_enclosing(rest, depth - 1, inside)
        _, True ->
          Some(Open(kind: kind(tok, rest), bracket: tok, before: rest, inside:))
        _, _ -> do_enclosing(rest, depth, inside)
      }
    }
  }
}

fn kind(bracket: Tok, before: List(Tok)) {
  case bracket.token, before {
    t.LeftBrace, [Tok(token: t.RightArrow, ..), ..] -> Body
    t.LeftBrace, [Tok(token: t.Let, ..), ..] -> Fields
    t.LeftBrace, _ ->
      case match_before(before, 0, []) {
        Ok(#(start, subject)) -> Branches(start:, subject:)
        Error(Nil) ->
          case enclosing(before) {
            Some(Open(kind: Value(_), ..)) | Some(Open(kind: Fields, ..)) ->
              Fields
            Some(Open(kind: Parameters, inside:, ..)) if inside != [] ->
              case closes_before_arrow(before, bracket) {
                True -> Fields
                False -> Record
              }
            _ -> Record
          }
      }
    t.LeftSquare, [previous, ..] ->
      case ends_value(previous) && previous.end == bracket.start {
        True -> Index
        False -> Items
      }
    t.LeftSquare, [] -> Items
    _, [Tok(token: t.Uppername(_), ..) as tag, ..before] ->
      case before, enclosing(before) {
        [Tok(token: t.RightArrow, ..), ..], _ -> Arguments
        _, Some(Open(kind: Branches(..), ..)) -> Value(tag)
        _, _ -> Arguments
      }
    _, [previous, ..] ->
      case ends_value(previous) {
        True -> Arguments
        False -> Parameters
      }
    _, [] -> Parameters
  }
}

// A record straight after the bracket of parameters, or a comma, can be a pattern.
// Without knowing what follows assume it is a pattern if the brackets hold nothing else.
fn closes_before_arrow(before: List(Tok), _bracket) {
  case before {
    [Tok(token: t.LeftParen, ..), ..] | [Tok(token: t.Comma, ..), ..] -> True
    _ -> False
  }
}

/// The `match` and its subject, if the tokens before a brace are those.
fn match_before(before: List(Tok), depth, subject) {
  case before {
    [] -> Error(Nil)
    [tok, ..rest] -> {
      let more = [tok, ..subject]
      case is_closer(tok), is_opener(tok), tok.token {
        _, _, t.Match if depth == 0 -> Ok(#(tok, subject))
        // Two groups of braces next to each other, this does not belong to that match.
        _, _, t.RightBrace if subject == [] -> Error(Nil)
        True, _, _ -> match_before(rest, depth + 1, more)
        _, True, _ if depth == 0 -> Error(Nil)
        _, True, _ -> match_before(rest, depth - 1, more)
        _, _, t.Let
        | _, _, t.Equal
        | _, _, t.Comma
        | _, _, t.Colon
          if depth == 0
        -> Error(Nil)
        _, _, t.RightArrow if depth == 0 -> Error(Nil)
        _, _, _ -> match_before(rest, depth, more)
      }
    }
  }
}

fn is_opener(tok: Tok) {
  case tok.token {
    t.LeftParen | t.LeftBrace | t.LeftSquare -> True
    _ -> False
  }
}

fn is_closer(tok: Tok) {
  case tok.token {
    t.RightParen | t.RightBrace | t.RightSquare -> True
    _ -> False
  }
}

fn closer(tok: Tok) {
  case tok.token {
    t.LeftParen -> ")"
    t.LeftBrace -> "}"
    _ -> "]"
  }
}

fn ends_value(tok: Tok) {
  case tok.token {
    t.Name(_) | t.Uppername(_) | t.RightParen | t.RightSquare | t.RightBrace ->
      True
    _ -> False
  }
}

/// The tokens inside the brackets that start these tokens, the closing bracket and the rest.
fn balanced(tokens) -> Result(#(List(Tok), Tok, List(Tok)), Nil) {
  case tokens {
    [first, ..rest] ->
      case is_opener(first) {
        True -> do_balanced(rest, 0, [])
        False -> Error(Nil)
      }
    [] -> Error(Nil)
  }
}

fn do_balanced(tokens, depth, acc) {
  case tokens {
    [] -> Error(Nil)
    [tok, ..rest] ->
      case is_opener(tok), is_closer(tok) {
        True, _ -> do_balanced(rest, depth + 1, [tok, ..acc])
        _, True if depth == 0 -> Ok(#(list.reverse(acc), tok, rest))
        _, True -> do_balanced(rest, depth - 1, [tok, ..acc])
        _, _ -> do_balanced(rest, depth, [tok, ..acc])
      }
  }
}

/// The contents of the open bracket, the closing bracket and the rest.
fn whole(open: Open, at) {
  balanced(list.append(open.inside, at))
}

/// Split at the commas that are not inside another bracket.
fn separate(tokens: List(Tok)) -> List(List(Tok)) {
  let #(_, item, items) =
    list.fold(tokens, #(0, [], []), fn(acc, tok) {
      let #(depth, item, items) = acc
      case is_opener(tok), is_closer(tok), tok.token {
        True, _, _ -> #(depth + 1, [tok, ..item], items)
        _, True, _ -> #(depth - 1, [tok, ..item], items)
        _, _, t.Comma if depth == 0 -> #(depth, [], [list.reverse(item), ..items])
        _, _, _ -> #(depth, [tok, ..item], items)
      }
    })
  let items = case item {
    [] -> items
    _ -> [list.reverse(item), ..items]
  }
  list.reverse(items)
}

/// The source of some tokens.
fn code(place: Place, tokens: List(Tok)) {
  case tokens, list.last(tokens) {
    [first, ..], Ok(last) -> slice(place.source, first.start, last.end)
    _, _ -> ""
  }
}

/// The same but short enough for one line of an example.
fn short(place, tokens, otherwise) {
  let code = code(place, tokens)
  case string.length(code) > 50 || string.contains(code, "\n") {
    True -> otherwise
    False -> code
  }
}

pub fn slice(source: String, start: Int, end: Int) -> String {
  let bits = bit_array.from_string(source)
  let size = bit_array.byte_size(bits)
  let start = int.clamp(start, 0, size)
  let end = int.clamp(end, start, size)
  bit_array.slice(bits, start, end - start)
  |> result.try(bit_array.to_string)
  |> result.unwrap("")
}

fn on(tok: Tok, text) {
  Label(tok.start, tok.end, text)
}

fn over(tokens: List(Tok), text) {
  case tokens, list.last(tokens) {
    [first, ..], Ok(last) -> Label(first.start, last.end, text)
    _, _ -> Label(0, 0, text)
  }
}

fn replace(tok: Tok, text) {
  Edit(tok.start, tok.end, text)
}

fn insert(at, text) {
  Edit(at, at, text)
}

fn remove(tok) {
  replace(tok, "")
}

/// Remove a token and the space after it.
fn remove_word(place: Place, tok: Tok) {
  case slice(place.source, tok.end, tok.end + 1) {
    " " -> Edit(tok.start, tok.end + 1, "")
    _ -> remove(tok)
  }
}

fn simple(title, labels, edits) {
  Ok(Diagnostic(title:, labels:, help: None, edits:))
}

// Characters

fn escaped_source(place: Place) {
  case place.at {
    [Tok(token: t.UnexpectedGrapheme("\\"), start:, end:, ..), ..] -> {
      let rest = slice(place.source, end, location.byte_size(place.source))
      case rest {
        "n" <> _ | "t" <> _ | "r" <> _ | "\"" <> _ ->
          simple(
            "the source of a program has real line breaks and quotes, `\\n` and `\\\"` are only for use inside text",
            [Label(start, end + 1, "the program is escaped from here on")],
            unescape("\\" <> rest, start, []),
          )
        _ ->
          simple(
            "`\\` is only used inside text",
            [Label(start, end, "remove this")],
            [Edit(start, end, "")],
          )
      }
    }
    _ -> Error(Nil)
  }
}

fn unescape(rest, at, acc) {
  let found = fn(text, rest) {
    unescape(rest, at + 2, [Edit(at, at + 2, text), ..acc])
  }
  case rest {
    "" -> list.reverse(acc)
    "\\n" <> rest -> found("\n", rest)
    "\\t" <> rest -> found("\t", rest)
    "\\r" <> rest -> found("\r", rest)
    "\\\"" <> rest -> found("\"", rest)
    "\\\\" <> rest -> found("\\", rest)
    _ ->
      case string.pop_grapheme(rest) {
        Ok(#(char, rest)) -> unescape(rest, at + location.byte_size(char), acc)
        Error(Nil) -> list.reverse(acc)
      }
  }
}

fn escape(place: Place) {
  case place.at {
    [Tok(token: t.InvalidEscape(_), start:, ..), ..] -> {
      let text =
        slice(place.source, start + 1, location.byte_size(place.source))
      let at = start + 1 + valid_escapes(text, 0)
      let escape = slice(place.source, at, at + 2)
      simple(
        "the escapes in text are `\\n`, `\\t`, `\\r`, `\\\"` and `\\\\`, write any other character as itself",
        [
          Label(
            at,
            at + 2,
            "write `\\"
              <> escape
              <> "` for a backslash followed by `"
              <> string.drop_start(escape, 1)
              <> "`",
          ),
        ],
        [insert(at, "\\")],
      )
    }
    _ -> Error(Nil)
  }
}

/// The size of the text before the first escape that is not valid.
fn valid_escapes(text, size) {
  case text {
    "\\n" <> rest
    | "\\t" <> rest
    | "\\r" <> rest
    | "\\\"" <> rest
    | "\\\\" <> rest -> valid_escapes(rest, size + 2)
    "\\" <> _ | "" -> size
    _ ->
      case string.pop_grapheme(text) {
        Ok(#(char, rest)) ->
          valid_escapes(rest, size + location.byte_size(char))
        Error(Nil) -> size
      }
  }
}

fn unterminated(place: Place) {
  case place.at {
    [Tok(token: t.UnterminatedString(_), start:, ..), ..] ->
      simple(
        "text ends with `\"`, a quote inside text is written `\\\"`",
        [Label(start, start + 1, "this text does not end")],
        [],
      )
    _ -> Error(Nil)
  }
}

// Names

/// `sumDigits`
fn capital_in_name(place: Place) {
  let joined = fn(tok: Tok, previous: Option(Tok)) {
    case tok.token, previous {
      t.Uppername(_), Some(Tok(token: t.Name(_), end:, ..)) -> end == tok.start
      _, _ -> False
    }
  }
  use place <- result.try(at_or_before(place, joined))
  case place.before, place.at {
    [Tok(token: t.Name(first), start:, ..), ..],
      [Tok(token: t.Uppername(second), end:, ..), ..]
    -> {
      let name = unique(snake_case(first <> second), place)
      let edits = rename_pairs(place.tokens, first, second, name, [])
      simple(
        "names are lower case with underscores, a capital letter starts a tag",
        [Label(start, end, "write `" <> name <> "`")],
        edits,
      )
    }
    _, _ -> Error(Nil)
  }
}

fn rename_pairs(tokens: List(Tok), first, second, name, acc) {
  case tokens {
    [
      Tok(t.Name(a), start:, end:, ..),
      Tok(t.Uppername(b), start: next, end: last, ..),
      ..rest
    ]
      if a == first && b == second && end == next
    -> rename_pairs(rest, first, second, name, [Edit(start, last, name), ..acc])
    [_, ..rest] -> rename_pairs(rest, first, second, name, acc)
    [] -> list.reverse(acc)
  }
}

/// `let N = 5`, `(A, B) -> { ... }` and `{Name: "Ann"}`
fn capital_name(place: Place) {
  let kind = option.map(place.open, fn(open) { open.kind })
  case place.at, place.before, kind {
    [Tok(t.Uppername(name), ..) as tok, ..rest], [previous, ..], _ -> {
      let is_name = case previous.token, kind, rest {
        t.Let, _, _ -> True
        t.LeftBrace, Some(Record), _
        | t.Comma, Some(Record), _
        | _, Some(Fields), _
        -> True
        _, Some(Parameters), [Tok(t.Comma, ..), ..]
        | _, Some(Parameters), [Tok(t.RightParen, ..), ..]
        -> True
        t.LeftBrace, Some(Body), [Tok(t.Colon, ..), ..] -> True
        _, _, _ -> False
      }
      use <- bool.guard(!is_name, Error(Nil))
      case place.open, rest {
        Some(Open(kind: Record, ..) as open), [Tok(t.Colon, ..), ..] ->
          tagged_record(place, open, tok, name)
        _, _ -> Ok(lower_case(place, tok, name))
      }
    }
    _, _, _ -> Error(Nil)
  }
}

fn lower_case(place: Place, tok, name) {
  let new = unique(snake_case(name), place)
  let edits =
    capital_names(place.tokens, t.Uppername(name), [])
    |> list.map(replace(_, new))
  Diagnostic(
    "names are lower case with underscores, a capital letter starts a tag",
    [on(tok, "write `" <> new <> "`")],
    None,
    edits,
  )
}

/// Where a word is a name and not a tag. A call is of a tag if the word is a tag in a branch.
fn capital_names(tokens: List(Tok), token, acc) {
  let is_tag = is_branch_tag(tokens, token)
  do_capital_names(tokens, token, is_tag, acc)
}

fn is_branch_tag(tokens: List(Tok), token) {
  case tokens {
    [
      a,
      Tok(t.LeftParen, ..),
      _,
      Tok(t.RightParen, ..),
      Tok(t.RightArrow, ..),
      ..
    ]
      if a.token == token
    -> True
    [_, ..rest] -> is_branch_tag(rest, token)
    [] -> False
  }
}

fn do_capital_names(tokens: List(Tok), token, is_tag, acc) {
  case tokens {
    [] -> list.reverse(acc)
    [tok, Tok(t.LeftParen, ..), ..rest] if tok.token == token && is_tag ->
      do_capital_names(rest, token, is_tag, acc)
    [tok, ..rest] if tok.token == token ->
      do_capital_names(rest, token, is_tag, [tok, ..acc])
    [_, ..rest] -> do_capital_names(rest, token, is_tag, acc)
  }
}

const tagged_rule = "a tagged value is a tag called with its value, `Add(5)`"

/// `GET: {}` and `Ok: {exit, output} -> { ... }`, as types are written.
fn tag_colon(place: Place) {
  case place.at, place.before {
    [Tok(t.Colon, ..), ..rest], [Tok(t.Uppername(name), ..) as tag, ..before] -> {
      let #(value, after) = tagged(rest, 0, [])
      use first <- result.try(list.first(value))
      use last <- result.try(list.last(value))
      let written = name <> "(" <> short(place, value, "...") <> ")"
      let edits = [Edit(tag.end, first.start, "("), insert(last.end, ")")]
      case place.open, before, after {
        // All that is in the brackets, as in `[GET: {}]`
        Some(Open(kind: Items, bracket:, ..)), [open, ..], [close, ..]
        | Some(Open(kind: Parameters, bracket:, ..)), [open, ..], [close, ..]
          if bracket == open && close.token != t.Comma
        ->
          simple(
            tagged_rule,
            [Label(open.start, close.end, "write `" <> written <> "`")],
            list.flatten([[remove(open)], edits, [remove(close)]]),
          )
        Some(Open(kind: Branches(..), ..)), _, _ ->
          simple(
            "a branch is `Tag(value) -> { ... }`",
            [Label(tag.start, last.end, "write `" <> written <> "`")],
            edits,
          )
        _, _, _ ->
          simple(
            tagged_rule,
            [Label(tag.start, last.end, "write `" <> written <> "`")],
            edits,
          )
      }
    }
    _, _ -> Error(Nil)
  }
}

/// The value after the colon.
fn tagged(tokens: List(Tok), depth, acc) {
  case tokens {
    [] -> #(list.reverse(acc), [])
    [tok, ..rest] ->
      case is_opener(tok), is_closer(tok), tok.token {
        True, _, _ -> tagged(rest, depth + 1, [tok, ..acc])
        _, True, _ if depth == 0 -> #(list.reverse(acc), tokens)
        _, True, _ -> tagged(rest, depth - 1, [tok, ..acc])
        _, _, t.Comma
        | _, _, t.RightArrow
        | _, _, t.Bar
        | _, _, t.Let
          if depth == 0
        -> #(list.reverse(acc), tokens)
        _, _, _ if depth == 0 && tok.starts_line && acc != [] -> #(
          list.reverse(acc),
          tokens,
        )
        _, _, _ -> tagged(rest, depth, [tok, ..acc])
      }
  }
}

/// `@std/list`
fn package_path(place: Place) {
  case place.before, place.at {
    [Tok(t.Name(_), ..), Tok(t.At, ..) as at, ..],
      [Tok(t.UnexpectedGrapheme("/"), ..), Tok(t.Name(module), ..) as last, ..]
    ->
      Ok(
        Diagnostic(
          "a package is `@name` and its modules are fields, there are no paths",
          [Label(at.start, last.end, "the standard library is `@standard`")],
          Some(Write("let {" <> module <> "} = @standard")),
          [],
        ),
      )
    _, _ -> Error(Nil)
  }
}

/// `f(({a: 1}))`, the record is taken for a pattern because of the brackets.
fn grouped_record(place: Place) {
  case place.open {
    Some(Open(kind: Fields, before: [Tok(t.LeftParen, ..) as open, ..], ..)) -> {
      let tokens =
        list.drop_while(place.tokens, fn(tok) { tok.start < open.start })
      case balanced(tokens) {
        Ok(#(_, _, [Tok(t.RightArrow, ..), ..])) | Error(Nil) -> Error(Nil)
        Ok(#(_, close, _)) ->
          simple(group_rule, [on(open, "remove this"), on(close, "and this")], [
            remove(open),
            remove(close),
          ])
      }
    }
    _ -> Error(Nil)
  }
}

/// `n -> { n }`
fn bare_parameter(place: Place) {
  let arrow = case place.at {
    [Tok(t.RightArrow, ..), ..] -> True
    _ -> False
  }
  use <- bool.guard(!arrow || in_branches(place), Error(Nil))
  case place.before {
    [Tok(t.Name(name), ..) as tok, previous, ..]
      if previous.token == t.Equal
      || previous.token == t.Comma
      || previous.token == t.LeftParen
      || previous.token == t.LeftBrace
    ->
      simple(
        "the parameters of a function are in parentheses, `(a, b) -> { ... }`",
        [on(tok, "write `(" <> name <> ")`")],
        [insert(tok.start, "("), insert(tok.end, ")")],
      )
    _ -> Error(Nil)
  }
}

/// `fn(x) -> { ... }` and `rec (x) -> { ... }`
fn named_function(place: Place) {
  case place.at, place.before {
    [Tok(t.RightArrow, ..), ..], [Tok(t.RightParen, ..), ..before] ->
      case enclosing(before) {
        Some(Open(
          kind: Arguments,
          before: [Tok(t.Name(name), ..) as word, ..],
          ..,
        )) ->
          case name {
            "fn" | "fun" | "func" | "function" | "lambda" ->
              simple(
                "a function is only `(a, b) -> { ... }`",
                [on(word, "remove this")],
                [remove_word(place, word)],
              )
            "rec" ->
              Ok(
                Diagnostic(
                  "a function is only `(a, b) -> { ... }`",
                  [on(word, "remove this, recursion uses `!fix`")],
                  Some(Write("let name = !fix((name, n) -> { ... })")),
                  [remove_word(place, word)],
                ),
              )
            _ -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

/// `{Add: 5}` is used in other languages for a tagged value.
fn tagged_record(place: Place, open: Open, tok, name) {
  case whole(open, place.at) {
    Ok(#(inside, close, _)) ->
      case separate(inside) {
        [[_, _, first, ..]] ->
          simple(
            tagged_rule,
            [
              Label(
                open.bracket.start,
                close.end,
                "write `"
                  <> name
                  <> "("
                  <> short(place, list.drop(inside, 2), "...")
                  <> ")`",
              ),
            ],
            [
              Edit(open.bracket.start, first.start, name <> "("),
              replace(close, ")"),
            ],
          )
        _ -> Ok(lower_case(place, tok, name))
      }
    Error(Nil) -> Ok(lower_case(place, tok, name))
  }
}

fn snake_case(name) {
  string.to_graphemes(name)
  |> list.fold(#("", "_"), fn(acc, char) {
    let #(done, previous) = acc
    let lower = string.lowercase(char)
    let starts_word =
      lower != char && previous != "_" && string.lowercase(previous) == previous
    case starts_word {
      True -> #(done <> "_" <> lower, char)
      False -> #(done <> lower, char)
    }
  })
  |> fn(acc) { acc.0 }
}

/// A name that the program does not use yet, and is not a keyword.
fn unique(name, place: Place) {
  let used =
    list.any(place.tokens, fn(tok) {
      tok.token == t.Name(name)
      || tok.token != t.Name(name)
      && is_word(tok, name)
    })
  case used {
    True -> unique(name <> "_value", place)
    False -> name
  }
}

fn is_word(tok: Tok, name) {
  case tok.token {
    t.Let | t.Match | t.Perform | t.Deep | t.Handle | t.Import | t.Todo ->
      t.to_string(tok.token) == name
    _ -> False
  }
}

/// `let todo = 1`, `({handle}) -> { ... }` and `state.deep`
fn keyword_name(place: Place) {
  let keyword = case place.before, place.at, place.open {
    _, [Tok(t.Dot, ..), tok, ..], _ -> Ok(tok)
    [Tok(t.Let, ..), ..], [tok, ..], _ -> Ok(tok)
    [Tok(t.LeftBrace, ..), ..], [tok, Tok(t.Colon, ..), ..], _
    | [Tok(t.LeftBrace, ..), ..], [tok, Tok(t.Comma, ..), ..], _
    | [Tok(t.LeftBrace, ..), ..], [tok, Tok(t.RightBrace, ..), ..], _
    -> Ok(tok)
    [Tok(t.Comma, ..), ..], [tok, ..], Some(Open(kind: Record, ..))
    | _, [tok, ..], Some(Open(kind: Fields, ..))
    -> Ok(tok)
    _, [tok, next, ..], Some(Open(kind: Parameters, ..))
    | _, [tok, next, ..], Some(Open(kind: Value(_), ..))
      if next.token == t.Comma || next.token == t.RightParen
    -> Ok(tok)
    _, _, _ -> Error(Nil)
  }
  use tok <- result.try(keyword)
  use #(word, name) <- result.try(case tok.token {
    t.Todo -> Ok(#("todo", "remaining"))
    t.Handle -> Ok(#("handle", "handle_value"))
    t.Perform -> Ok(#("perform", "perform_value"))
    t.Deep -> Ok(#("deep", "depth"))
    t.Import -> Ok(#("import", "import_value"))
    t.Match -> Ok(#("match", "match_value"))
    t.Let -> Ok(#("let", "let_value"))
    _ -> Error(Nil)
  })
  let name = unique(name, place)
  let edits = case tok.token {
    // These keep their meaning in the rest of the program.
    t.Match | t.Let -> [replace(tok, name)]
    _ ->
      place.tokens
      |> rename_keyword(tok.token, name, [])
  }
  simple(
    "the keywords `let`, `match`, `perform`, `handle`, `import`, `deep` and `todo` can not be used as names",
    [
      on(
        tok,
        "choose a name that is not `" <> word <> "`, such as `" <> name <> "`",
      ),
    ],
    edits,
  )
}

fn rename_keyword(tokens: List(Tok), keyword, name, acc) {
  case tokens {
    [tok, Tok(t.Uppername(_), ..), ..rest] if tok.token == keyword ->
      rename_keyword(rest, keyword, name, acc)
    [tok, Tok(t.String(_), ..), ..rest]
      if tok.token == keyword && keyword == t.Import
    -> rename_keyword(rest, keyword, name, acc)
    [tok, ..rest] if tok.token == keyword ->
      rename_keyword(rest, keyword, name, [replace(tok, name), ..acc])
    [_, ..rest] -> rename_keyword(rest, keyword, name, acc)
    [] -> list.reverse(acc)
  }
}

// Punctuation from other languages

/// `let x = 1;`
fn separator(place: Place) {
  let title = "nothing separates bindings, write each `let` on its own line"
  case place.at {
    // The line can be cut before it, so the label says what it is.
    [Tok(t.UnexpectedGrapheme(";"), ..) as tok, next, ..] if !next.starts_line ->
      simple(title, [on(tok, "start a new line here instead of `;`")], [
        replace(tok, "\n"),
      ])
    [Tok(t.UnexpectedGrapheme(";"), ..) as tok, ..] ->
      simple(title, [on(tok, "remove this `;`")], [remove(tok)])
    [Tok(t.Comma, ..) as tok, Tok(t.Let, ..), ..] ->
      simple(title, [on(tok, "remove this `,`")], [remove(tok)])
    _ -> Error(Nil)
  }
}

/// `'text'`
fn quotes(place: Place) {
  case place.at {
    [Tok(t.UnexpectedGrapheme(quote), start:, end:, ..), ..]
      if quote == "'" || quote == "`"
    -> {
      let rest = slice(place.source, end, location.byte_size(place.source))
      let edits = case string.split_once(rest, quote) {
        Ok(#(text, _)) ->
          case string.contains(text, "\n") {
            True -> []
            False -> [
              Edit(
                start,
                end + location.byte_size(text) + 1,
                "\"" <> string.replace(text, "\"", "\\\"") <> "\"",
              ),
            ]
          }
        Error(Nil) -> []
      }
      let label = case edits {
        [Edit(start, end, text)] -> Label(start, end, "write `" <> text <> "`")
        _ -> Label(start, end, "write `\"`")
      }
      simple("text has double quotes, `\"hello\"`", [label], edits)
    }
    _ -> Error(Nil)
  }
}

/// `# comment`, `/* comment */` and `-- comment`
fn comment(place: Place) {
  let hash = case place.before, place.at {
    [Tok(t.Hash, ..) as hash, ..], _ | _, [Tok(t.Hash, ..) as hash, ..] ->
      case slice(place.source, hash.end, hash.end + 1) {
        " " | "#" | "\t" -> Ok(hash)
        _ -> Error(Nil)
      }
    _, [Tok(t.Minus, ..) as a, Tok(t.Minus, ..) as b, ..]
    | [Tok(t.Minus, ..) as a, ..], [Tok(t.Minus, ..) as b, ..]
      if a.end == b.start
    -> Ok(Tok(..a, end: b.end))
    _, _ -> Error(Nil)
  }
  use tok <- result.try(hash)
  simple("comments start with `//`", [on(tok, "write `//`")], [
    replace(tok, "//"),
  ])
}

/// A function that starts on a new line, it was read as a call of the line before.
fn line_start(place: Place) {
  // Between branches this is the branch for all other tags.
  use <- bool.guard(in_branches(place), Error(Nil))
  case place.before, place.at {
    [Tok(t.RightParen, ..) as last, ..before], [Tok(t.RightArrow, ..), ..rest]
    ->
      case enclosing(before) {
        Some(Open(kind: Arguments, bracket:, before: [previous, ..], ..))
        | Some(Open(kind: Parameters, bracket:, before: [previous, ..], ..)) -> {
          use <- bool.guard(!bracket.starts_line, Error(Nil))
          let name = unique("function", place)
          let edits = case balanced(rest) {
            Ok(#(_, close, _)) -> [
              insert(bracket.start, "let " <> name <> " = "),
              insert(close.end, "\n" <> name),
            ]
            Error(Nil) -> []
          }
          simple(
            "a line that starts with `(` is a call of the line before, give a function a name with `let`",
            [
              Label(
                bracket.start,
                last.end,
                "write `let "
                  <> name
                  <> " = ` before this and end with `"
                  <> name
                  <> "`",
              ),
              on(previous, "this is called"),
            ],
            edits,
          )
        }
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

fn in_branches(place: Place) {
  case place.open {
    Some(Open(kind: Branches(..), ..)) -> True
    _ -> False
  }
}

/// `[1 2]` and `f(a b)`
fn missing_comma(place: Place) {
  let separated = case place.open {
    Some(Open(kind: Items, ..))
    | Some(Open(kind: Arguments, ..))
    | Some(Open(kind: Parameters, ..))
    | Some(Open(kind: Record, ..))
    | Some(Open(kind: Fields, ..)) -> True
    _ -> False
  }
  case place.before, place.at {
    [previous, ..], [Tok(t.Bar, ..) as bar, ..] if separated ->
      case ends_value(previous) {
        True ->
          simple(
            "a list is `[1, 2, 3]` or `[first, ..rest]`",
            [on(bar, "write `, ..`")],
            [replace(bar, ", ..")],
          )
        False -> Error(Nil)
      }
    [previous, ..], [next, ..] if separated -> {
      let follows = case next.token {
        t.Name(_)
        | t.Uppername(_)
        | t.String(_)
        | t.Integer(_)
        | t.DotDot
        | t.Bang
        | t.LeftBrace
        | t.LeftSquare
        | t.LeftParen -> True
        _ -> False
      }
      let ends = case previous.token {
        t.String(_) | t.Integer(_) -> True
        _ -> ends_value(previous)
      }
      use <- bool.guard(!follows || !ends, Error(Nil))
      simple(
        "items, fields, parameters and arguments are separated by `,`",
        [on(previous, "write `,` after this")],
        [insert(previous.end, ",")],
      )
    }
    _, _ -> Error(Nil)
  }
}

/// Words that start a statement in other languages.
fn leading_word(place: Place) {
  let bindings = "a value or function is named with `let name = value`"
  case place.before, place.at {
    [Tok(t.Name("rec"), ..) as word, Tok(t.Let, ..), ..], [next, ..]
    | [Tok(t.Name("mut"), ..) as word, Tok(t.Let, ..), ..], [next, ..]
    ->
      case next.token {
        t.Name(name) ->
          Ok(Diagnostic(
            bindings,
            [on(word, "remove this, recursion uses `!fix`")],
            Some(Write(
              "let " <> name <> " = !fix((" <> name <> ", n) -> { ... })",
            )),
            recursive(place, word, name),
          ))
        _ -> Error(Nil)
      }
    [Tok(t.Name("letrec"), ..) as word, ..], [Tok(t.Name(name), ..), ..]
    | [Tok(t.Name("rec"), ..) as word, ..], [Tok(t.Name(name), ..), ..]
    ->
      Ok(
        Diagnostic(
          bindings,
          [on(word, "write `let`, recursion uses `!fix`")],
          Some(Write(
            "let " <> name <> " = !fix((" <> name <> ", n) -> { ... })",
          )),
          [replace(word, "let"), ..list.drop(recursive(place, word, name), 1)],
        ),
      )
    [Tok(t.Name(name), ..) as word, ..], [next, ..] ->
      case name {
        "in" ->
          simple(
            "nothing separates bindings, write each `let` on its own line",
            [on(word, "remove this")],
            [remove_word(place, word)],
          )
        "return" ->
          simple(
            "the last expression of a body is its value, there is no `return`",
            [on(word, "remove this")],
            [remove_word(place, word)],
          )
        "def"
        | "define"
        | "fn"
        | "fun"
        | "func"
        | "function"
        | "const"
        | "var"
        | "val" ->
          case next.token {
            t.Name(_) ->
              simple(bindings, [on(word, "write `let`")], [replace(word, "let")])
            _ -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

/// `let rec f = (x) -> { ... }` as `let f = !fix((f, x) -> { ... })`
fn recursive(place: Place, word, name) {
  let fix = case place.at {
    [_, Tok(t.Equal, ..), Tok(t.LeftParen, ..) as open, ..rest] ->
      case expression([open, ..rest]) {
        Ok(#(function, _)) ->
          list.last(function)
          |> result.map(fn(last) {
            [
              insert(open.start, "!fix("),
              insert(open.end, name <> ", "),
              insert(last.end, ")"),
            ]
          })
        Error(Nil) -> Error(Nil)
      }
    _ -> Error(Nil)
  }
  [remove_word(place, word), ..result.unwrap(fix, [])]
}

/// `(x) => { ... }`
fn fat_arrow(place: Place) {
  case place.at {
    [Tok(t.Equal, ..) as a, Tok(t.UnexpectedGrapheme(">"), ..) as b, ..]
      if a.end == b.start
    ->
      simple(
        "functions and branches use the arrow `->`",
        [Label(a.start, b.end, "write `->`")],
        [Edit(a.start, b.end, "->")],
      )
    _ -> Error(Nil)
  }
}

/// `1.5`, `items.0` and `result.Ok`
fn dot(place: Place) {
  case place.before, place.at {
    [Tok(t.Integer(_), ..) as a, ..],
      [Tok(t.Dot, ..), Tok(t.Integer(_), ..) as b, ..]
    ->
      simple(
        "numbers are integers, there are no decimals",
        [
          Label(
            a.start,
            b.end,
            "use a smaller unit, such as cents or thousandths",
          ),
        ],
        [],
      )
    _, [Tok(t.Dot, ..) as a, Tok(t.Integer(_), ..) as b, ..] ->
      Ok(no_index(place, Label(a.start, b.end, "items have no position")))
    _, [Tok(t.Dot, ..) as a, Tok(t.Uppername(tag), ..) as b, ..] ->
      Ok(
        Diagnostic(
          "the value inside of a tag is only available in a branch of `match`",
          [Label(a.start, b.end, "match on this value instead")],
          Some(Write(
            "match value {\n  "
            <> tag
            <> "(inner) -> { ... }\n  | (_) -> { ... }\n}",
          )),
          [],
        ),
      )
    _, _ -> Error(Nil)
  }
}

// Operators

/// `a + b * c`, `a == b` and `a < b`
fn operator(place: Place) {
  use #(operator, _) <- result.try(operator_at(place.at))
  let assert [first, ..] = place.at
  let chain = operands(place.at, [])
  case operand_before(place.before), chain {
    Ok([start, ..] as left), [_, ..] -> {
      let text = fn(tokens) { code(place, tokens) }
      let is_text =
        list.any([left, ..list.map(chain, fn(pair) { pair.1 })], fn(tokens) {
          let text = text(tokens)
          string.starts_with(text, "\"")
          || string.starts_with(text, "!string_")
          || string.starts_with(text, "!int_to_string")
        })
      let chain =
        list.map(chain, fn(pair) {
          case pair.0 {
            "+" if is_text -> #("++", pair.1)
            operator -> #(operator, pair.1)
          }
        })
      let #(before, after) =
        list.split_while(chain, fn(pair) { result.is_ok(called(pair.0)) })
      let build = fn(first, rest: List(#(String, List(Tok)))) {
        let rest = list.map(rest, fn(pair) { #(pair.0, text(pair.1)) })
        let #(built, _) = climb(text(first), rest, 0)
        built
      }
      let left_side = build(left, before)
      let end =
        list.last(chain)
        |> result.try(fn(pair) { list.last(pair.1) })
        |> result.unwrap(first)
      let label = Label(start.start, end.end, _)
      case after {
        [] ->
          simple(operator_rule, [label("write `" <> left_side <> "`")], [
            Edit(start.start, end.end, left_side),
          ])
        [#(operator, right), ..rest] ->
          Ok(
            Diagnostic(
              operator_rule,
              [label("call a builtin and match on what it returns")],
              Some(Write(compared(operator, left_side, build(right, rest)))),
              [],
            ),
          )
      }
    }
    // `-n`
    _, [#("-", value), ..] ->
      case list.last(value) {
        Ok(last) -> {
          let text = "!int_subtract(0, " <> code(place, value) <> ")"
          simple(
            operator_rule,
            [Label(first.start, last.end, "write `" <> text <> "`")],
            [Edit(first.start, last.end, text)],
          )
        }
        Error(Nil) -> Error(Nil)
      }
    _, _ ->
      simple(
        operator_rule,
        [on(first, "`" <> operator <> "` is not part of the language")],
        [],
      )
  }
}

const operator_rule = "there are no operators, call a builtin or function"

/// Each operator with the value after it.
fn operands(tokens, acc) {
  case operator_at(tokens) {
    Ok(#(operator, size)) ->
      case expression(list.drop(tokens, size)) {
        Ok(#(value, rest)) -> operands(rest, [#(operator, value), ..acc])
        Error(Nil) -> list.reverse(acc)
      }
    Error(Nil) -> list.reverse(acc)
  }
}

/// The function that does the same as an operator.
fn called(operator) {
  case operator {
    "+" -> Ok("!int_add")
    "-" -> Ok("!int_subtract")
    "*" -> Ok("!int_multiply")
    "++" | "<>" | "^" -> Ok("!string_append")
    "==" -> Ok("!equal")
    "&&" -> Ok("boolean.and")
    "||" -> Ok("boolean.or")
    _ -> Error(Nil)
  }
}

fn binds(operator) {
  case operator {
    "||" -> 1
    "&&" -> 2
    "==" -> 3
    "*" -> 5
    _ -> 4
  }
}

/// Nest calls in the order that operators apply.
fn climb(left, rest: List(#(String, String)), least) {
  case rest {
    [#(operator, right), ..rest] ->
      case binds(operator) >= least {
        True -> {
          let #(right, rest) = climb(right, rest, binds(operator) + 1)
          let name = called(operator) |> result.unwrap(operator)
          climb(name <> "(" <> left <> ", " <> right <> ")", rest, least)
        }
        False -> #(left, [#(operator, right), ..rest])
      }
    [] -> #(left, [])
  }
}

/// Operators where the result is taken apart with `match`.
fn compared(operator, a, b) {
  let matched = fn(name, branches) {
    "match "
    <> name
    <> "("
    <> a
    <> ", "
    <> b
    <> ") {\n  "
    <> string.join(branches, "\n  ")
    <> "\n}"
  }
  let rest = "| (_) -> { ... }"
  case operator {
    "<" -> matched("!int_compare", ["Lt(_) -> { ... }", rest])
    ">" -> matched("!int_compare", ["Gt(_) -> { ... }", rest])
    "<=" -> matched("!int_compare", ["Gt(_) -> { ... }", "| (_) -> { ... }"])
    ">=" -> matched("!int_compare", ["Lt(_) -> { ... }", "| (_) -> { ... }"])
    "!=" -> matched("!equal", ["False(_) -> { ... }", "True(_) -> { ... }"])
    "/" ->
      matched("!int_divide", ["Ok(quotient) -> { ... }", "Error(_) -> { ... }"])
    "%" ->
      matched("!int_divide", [
        "Ok(quotient) -> { !int_subtract("
          <> a
          <> ", !int_multiply(quotient, "
          <> b
          <> ")) }",
        "Error(_) -> { ... }",
      ])
    "|>" -> b <> "(" <> a <> ")"
    _ -> "match condition {\n  True(_) -> { ... }\n  False(_) -> { ... }\n}"
  }
}

/// The operator and how many tokens it is made from.
fn operator_at(tokens: List(Tok)) {
  let characters = fn(a: Tok, b: Tok) {
    case a.end == b.start, character(a), character(b) {
      True, Ok(a), Ok(b) -> a <> b
      _, _, _ -> ""
    }
  }
  let double = case tokens {
    [a, b, ..] ->
      case characters(a, b) {
        "==" | "!=" | "<=" | ">=" | "&&" | "||" | "|>" | "++" | "<>" ->
          Ok(characters(a, b))
        _ -> Error(Nil)
      }
    _ -> Error(Nil)
  }
  case double, tokens {
    Ok(found), _ -> Ok(#(found, 2))
    _, [tok, ..] ->
      case character(tok) {
        Ok("+" as found)
        | Ok("-" as found)
        | Ok("*" as found)
        | Ok("/" as found)
        | Ok("%" as found)
        | Ok("<" as found)
        | Ok(">" as found)
        | Ok("?" as found)
        | Ok("^" as found) -> Ok(#(found, 1))
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

fn character(tok: Tok) {
  case tok.token {
    t.UnexpectedGrapheme(char) -> Ok(char)
    t.Equal -> Ok("=")
    t.Minus -> Ok("-")
    t.Bang -> Ok("!")
    t.Bar -> Ok("|")
    _ -> Error(Nil)
  }
}

/// A name, field, value or call that ends here.
fn operand_before(before: List(Tok)) -> Result(List(Tok), Nil) {
  case before {
    [Tok(t.Integer(_), ..) as tok, ..] | [Tok(t.String(_), ..) as tok, ..] ->
      Ok([tok])
    [Tok(t.Name(_), ..) as name, Tok(t.Dot, ..) as dot, ..rest] ->
      operand_before(rest) |> result.map(list.append(_, [dot, name]))
    [Tok(t.Name(_), ..) as name, Tok(t.Bang, ..) as bang, ..] ->
      Ok([bang, name])
    [Tok(t.Name(_), ..) as name, ..] -> Ok([name])
    [Tok(t.RightParen, ..) as close, ..rest] -> {
      use Open(bracket:, before:, inside:, ..) <- result.try(option.to_result(
        enclosing(rest),
        Nil,
      ))
      let arguments = case inside {
        [_, ..inside] -> [bracket, ..list.append(inside, [close])]
        [] -> [bracket, close]
      }
      operand_before(before) |> result.map(list.append(_, arguments))
    }
    _ -> Error(Nil)
  }
}

/// `if a { b } else { c }` and `if a then b else c`
fn if_else(place: Place) {
  let is_if = fn(tok: Tok, _) { tok.token == t.Name("if") }
  use place <- result.try(rewind(place, is_if))
  let assert [word, ..tokens] = place.at
  let #(condition, rest) = condition(tokens)
  let choice = choose(place, condition)
  let edits = case if_edits(place, word, condition, rest, choice) {
    Ok(edits) -> edits
    Error(Nil) -> []
  }
  let branches = case choice.yes_first {
    True -> [choice.yes <> " -> { ... }", choice.no <> " -> { ... }"]
    False -> [
      "// the side after `else`",
      choice.no <> " -> { ... }",
      choice.yes <> " -> { ... }",
    ]
  }
  Ok(Diagnostic(
    "there is no `if`, `match` chooses by the tag that a comparison returns",
    [on(word, "write `match`")],
    Some(Write(
      "match "
      <> choice.subject
      <> " {\n  "
      <> string.join(branches, "\n  ")
      <> "\n}",
    )),
    edits,
  ))
}

/// What to match instead of a condition, and the branches for each side.
type Choice {
  Choice(subject: String, yes: String, no: String, yes_first: Bool)
}

fn choose(place, condition) {
  let #(left, rest) = until_operator(condition, 0, [])
  let compared = case operator_at(rest) {
    Ok(#(operator, size)) -> {
      let right = list.drop(rest, size)
      let #(_, more) = until_operator(right, 0, [])
      let choice = fn(name, yes, no, yes_first) {
        let subject =
          name <> "(" <> code(place, left) <> ", " <> code(place, right) <> ")"
        Ok(Choice(subject:, yes:, no:, yes_first:))
      }
      case operator {
        _ if more != [] || left == [] || right == [] -> Error(Nil)
        "<" -> choice("!int_compare", "Lt(_)", "| (_)", True)
        ">" -> choice("!int_compare", "Gt(_)", "| (_)", True)
        "<=" -> choice("!int_compare", "| (_)", "Gt(_)", False)
        ">=" -> choice("!int_compare", "| (_)", "Lt(_)", False)
        "!=" -> choice("!equal", "False(_)", "True(_)", True)
        "==" -> choice("!equal", "True(_)", "False(_)", True)
        _ -> Error(Nil)
      }
    }
    Error(Nil) -> Error(Nil)
  }
  case compared, condition {
    Ok(choice), _ -> choice
    Error(Nil), [] -> Choice("condition", "True(_)", "False(_)", True)
    Error(Nil), _ -> Choice(code(place, condition), "True(_)", "False(_)", True)
  }
}

fn until_operator(tokens: List(Tok), depth, acc) {
  case tokens, operator_at(tokens) {
    [], _ -> #(list.reverse(acc), [])
    _, Ok(_) if depth == 0 -> #(list.reverse(acc), tokens)
    [tok, ..rest], _ -> until_operator(rest, step(depth, tok), [tok, ..acc])
  }
}

/// `match` with both sides, a comparison that needs `else` first has the sides swapped.
fn if_edits(place: Place, word: Tok, condition, tokens: List(Tok), choice) {
  let Choice(subject:, yes: yes_tag, no: no_tag, yes_first:) = choice
  let after = case tokens {
    [Tok(t.Name("then"), ..), ..rest] -> rest
    _ -> tokens
  }
  use #(yes, rest) <- result.try(if_part(place, word, after))
  // A condition that stays the same is not edited so that mistakes inside it can be found.
  let start = case condition {
    [first, ..] ->
      case subject == code(place, condition) {
        True -> [
          Edit(word.start, first.start, "match "),
          Edit(over(condition, "").end, yes.start, " { "),
        ]
        False -> [Edit(word.start, yes.start, "match " <> subject <> " { ")]
      }
    [] -> []
  }
  case rest, start {
    [Tok(t.Name("else"), ..), ..rest], [_, ..] -> {
      use #(no, _) <- result.map(if_part(place, word, rest))
      let yes_body =
        yes.open <> slice(place.source, yes.start, yes.end) <> yes.close
      let sides = case yes_first {
        True -> [
          insert(yes.start, yes_tag <> " -> " <> yes.open),
          Edit(
            yes.end,
            no.start,
            yes.close <> " " <> no_tag <> " -> " <> no.open,
          ),
          insert(no.end, no.close <> " }"),
        ]
        False -> [
          Edit(yes.start, no.start, no_tag <> " -> " <> no.open),
          insert(
            no.end,
            no.close <> " " <> yes_tag <> " -> " <> yes_body <> " }",
          ),
        ]
      }
      list.append(start, sides)
    }
    _, _ -> Error(Nil)
  }
}

/// One side of an `if`, with the braces that need to be added to it.
type Side {
  Side(start: Int, open: String, end: Int, close: String)
}

fn if_part(
  place: Place,
  word,
  tokens: List(Tok),
) -> Result(#(Side, List(Tok)), Nil) {
  let braces = balanced(tokens)
  case tokens, braces {
    [Tok(t.LeftBrace, ..) as open, ..], Ok(#(_, close, rest)) ->
      Ok(#(Side(open.start, "", close.end, ""), rest))
    [Tok(t.Name("if"), ..) as first, ..rest], _ -> {
      use #(end, rest) <- result.map(end_of_if(place, word, rest))
      #(Side(first.start, "{ ", end, " }"), rest)
    }
    [first, ..], _ -> {
      let #(body, rest) =
        take_until(tokens, 0, [], fn(tok) { tok.token == t.Name("else") })
      let body = case rest {
        [] -> body_after(word, tokens)
        _ -> body
      }
      use last <- result.map(list.last(body))
      #(Side(first.start, "{ ", last.end, " }"), rest)
    }
    [], _ -> Error(Nil)
  }
}

/// Everything up to the braces, it can have operators in it.
fn condition(tokens) {
  take_until(tokens, 0, [], fn(tok) {
    tok.token == t.LeftBrace || tok.token == t.Name("then")
  })
}

/// Split at the first token, that is not inside another bracket, where the test is true.
fn take_until(tokens: List(Tok), depth, acc, is_match) {
  case tokens {
    [] -> #(list.reverse(acc), [])
    [tok, ..rest] ->
      case depth == 0 && is_match(tok) {
        True -> #(list.reverse(acc), tokens)
        False -> take_until(rest, step(depth, tok), [tok, ..acc], is_match)
      }
  }
}

/// The end of an `if` inside of another one, from after the word.
fn end_of_if(place, word, tokens) {
  let #(_, rest) = condition(tokens)
  let rest = case rest {
    [Tok(t.Name("then"), ..), ..rest] -> rest
    _ -> rest
  }
  use #(yes, rest) <- result.try(if_part(place, word, rest))
  case rest {
    [Tok(t.Name("else"), ..), ..rest] ->
      if_part(place, word, rest)
      |> result.map(fn(part) {
        let #(side, rest) = part
        #(side.end, rest)
      })
    _ -> Ok(#(yes.end, rest))
  }
}

/// This place, or an earlier one, where the test is true.
fn at_or_before(place: Place, is_match) {
  case place.at, place.before {
    [tok, ..], [previous, ..] ->
      case is_match(tok, Some(previous)) {
        True -> Ok(place)
        False -> rewind(place, is_match)
      }
    _, _ -> rewind(place, is_match)
  }
}

/// The parser can read on after a mistake. Go back to the last token, in the same brackets
/// and binding, where the test is true. The test is also given the token before it.
fn rewind(
  place: Place,
  is_match: fn(Tok, Option(Tok)) -> Bool,
) -> Result(Place, Nil) {
  do_rewind(place.before, place.at, 0, is_match)
  |> result.map(fn(found) {
    let #(before, at) = found
    Place(..place, before:, at:, open: enclosing(before))
  })
}

fn do_rewind(before: List(Tok), at, depth, is_match) {
  case before {
    [] -> Error(Nil)
    [tok, ..rest] -> {
      let previous = list.first(rest) |> option.from_result
      case is_closer(tok), is_opener(tok), tok.token {
        _, _, _ if depth == 0 ->
          case is_match(tok, previous) {
            True -> Ok(#(rest, [tok, ..at]))
            False ->
              case is_closer(tok), is_opener(tok), tok.token {
                _, True, _ | _, _, t.Let -> Error(Nil)
                True, _, _ -> do_rewind(rest, [tok, ..at], 1, is_match)
                _, _, _ -> do_rewind(rest, [tok, ..at], 0, is_match)
              }
          }
        True, _, _ -> do_rewind(rest, [tok, ..at], depth + 1, is_match)
        _, True, _ -> {
          // The bracket that opens the group can be the start of an index.
          case depth == 1 && is_match(tok, previous) {
            True -> Ok(#(rest, [tok, ..at]))
            False -> do_rewind(rest, [tok, ..at], depth - 1, is_match)
          }
        }
        _, _, _ -> do_rewind(rest, [tok, ..at], depth, is_match)
      }
    }
  }
}

// Branches

const branch_rule =
  "`match` chooses by the tag of a value, the branches are `Tag(value) -> { ... }`"

type Branch {
  Branch(head: List(Tok), arrow: Tok)
}

/// The start of each branch and the bracket that ends the match.
fn branches(place: Place, open: Open) {
  use #(inside, close, _) <- result.try(whole(open, place.at))
  use branches <- result.map(do_branches(inside, []))
  #(branches, close)
}

fn do_branches(tokens: List(Tok), acc) {
  case tokens {
    [] -> Ok(list.reverse(acc))
    _ -> {
      let #(head, rest) =
        list.split_while(tokens, fn(tok) { tok.token != t.RightArrow })
      case head, rest {
        [_, ..], [arrow, ..rest] -> {
          let body = case balanced(rest) {
            Ok(#(_, _, rest)) -> Ok(rest)
            Error(Nil) -> expression(rest) |> result.map(fn(pair) { pair.1 })
          }
          use rest <- result.try(body)
          do_branches(rest, [Branch(head:, arrow:), ..acc])
        }
        _, _ -> Error(Nil)
      }
    }
  }
}

/// Is the error at the start of a branch?
fn at_branch(place: Place) {
  case place.open, place.before {
    Some(Open(kind: Branches(start:, subject:), ..) as open), [previous, ..] ->
      case previous.token {
        t.LeftBrace | t.RightBrace | t.Bar -> Ok(#(open, start, subject))
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

/// `_`, `| _`, `| (_)` and `other`
fn is_default(head: List(Tok)) {
  case list.map(head, fn(tok) { tok.token }) {
    [t.Name(_)]
    | [t.Bar, t.Name(_)]
    | [t.LeftParen, t.Name(_), t.RightParen]
    | [t.Bar, t.LeftParen, t.Name(_), t.RightParen] -> True
    _ -> False
  }
}

fn literal(head: List(Tok)) {
  case list.map(head, fn(tok) { tok.token }) {
    [t.String(_)] | [t.Integer(_)] | [t.Minus, t.Integer(_)] -> True
    _ -> False
  }
}

/// `"open" -> { ... }` and `0 -> { ... }`
fn value_branches(place: Place) {
  use #(open, start, subject) <- result.try(at_branch(place))
  let #(head, _) =
    list.split_while(place.at, fn(tok) { tok.token != t.RightArrow })
  let value = case place.at {
    [Tok(t.Minus, ..) as a, Tok(t.Integer(_), ..) as b, ..] -> [a, b]
    [tok, ..] -> [tok]
    [] -> []
  }
  use <- bool.guard(!literal(value), Error(Nil))
  let text = short(place, subject, "value")
  let example =
    "match !equal("
    <> text
    <> ", "
    <> code(place, value)
    <> ") {\n  True(_) -> { ... }\n  False(_) -> { ... }\n}"
  let edits = case branches(place, open) {
    Ok(#(branches, close)) if head == value ->
      compare_each(place, start, subject, branches, close)
      |> result.unwrap([])
    _ -> []
  }
  Ok(Diagnostic(
    branch_rule <> ". Compare numbers and text with `!equal`",
    [
      over(value, "this is a value and not a tag"),
      on(start, "in this `match`"),
    ],
    Some(Write(example)),
    edits,
  ))
}

/// Turn branches for values into a `match` for each value.
fn compare_each(
  place,
  start: Tok,
  subject,
  branches: List(Branch),
  close: Tok,
) {
  let simple =
    list.all(subject, fn(tok: Tok) {
      case tok.token {
        t.Name(_) | t.Dot -> True
        _ -> False
      }
    })
  let #(name, binding) = case simple {
    True -> #(code(place, subject), "")
    False -> {
      let name = unique("value", place)
      #(name, "let " <> name <> " = " <> code(place, subject) <> " ")
    }
  }
  let compare = fn(head) {
    "match !equal(" <> name <> ", " <> code(place, head) <> ") { True(_) "
  }
  case branches {
    [Branch(head: first, arrow:), ..rest] -> {
      use <- bool.guard(!literal(first), Error(Nil))
      use edits <- result.map(
        list.try_map(rest, fn(branch) {
          let Branch(head:, arrow:) = branch
          let assert [tok, ..] = head
          case literal(head), is_default(head) {
            True, _ ->
              Ok(Edit(tok.start, arrow.start, "False(_) -> { " <> compare(head)))
            _, True -> Ok(Edit(tok.start, arrow.start, "False(_) "))
            _, _ -> Error(Nil)
          }
        }),
      )
      let nested = list.count(rest, fn(branch) { literal(branch.head) })
      list.flatten([
        [Edit(start.start, arrow.start, binding <> compare(first))],
        edits,
        [insert(close.end, string.repeat(" } }", nested))],
      ])
    }
    [] -> Error(Nil)
  }
}

/// `[] -> { ... }` and `[first, ..rest] -> { ... }`
fn list_branches(place: Place) {
  use #(open, _, subject) <- result.try(at_branch(place))
  let #(head, _) =
    list.split_while(place.at, fn(tok) { tok.token != t.RightArrow })
  let is_list = case place.at {
    [Tok(t.LeftSquare, ..), ..] -> True
    _ -> result.is_ok(first_and_rest(head, place))
  }
  case is_list {
    True -> {
      let all = branches(place, open) |> result.map(fn(pair) { pair.0 })
      let heads = case all {
        Ok(branches) -> list.map(branches, fn(branch) { branch.head })
        Error(Nil) -> [head]
      }
      let #(first, rest) =
        list.find_map(heads, first_and_rest(_, place))
        |> result.unwrap(#("head", "tail"))
      let example =
        "match !list_pop("
        <> short(place, subject, "items")
        <> ") {\n  Ok("
        <> popped(first, rest)
        <> ") -> { ... }\n  Error(_) -> { ... }\n}"
      let edits = case all, subject {
        Ok([_] as branches), [_, ..] | Ok([_, _] as branches), [_, ..] ->
          pop_each(place, subject, branches) |> result.unwrap([])
        _, _ -> []
      }
      Ok(Diagnostic(
        branch_rule <> ". Take a list apart with `!list_pop`",
        [over(head, "this is a list and not a tag")],
        Some(Write(example)),
        edits,
      ))
    }
    False -> Error(Nil)
  }
}

fn popped(first, rest) {
  let field = fn(field, name) {
    case field == name {
      True -> field
      False -> field <> ": " <> name
    }
  }
  "{" <> field("head", first) <> ", " <> field("tail", rest) <> "}"
}

/// The names in `[first, ..rest]`, `[first | rest]` and `first :: rest`
fn first_and_rest(head: List(Tok), _place) {
  let head = list.map(head, fn(tok) { tok.token })
  let #(in_list, inner) = case head, list.last(head) {
    [t.LeftSquare, ..rest], Ok(t.RightSquare) -> #(True, without_last(rest))
    [t.LeftParen, ..rest], Ok(t.RightParen) -> #(False, without_last(rest))
    _, _ -> #(False, head)
  }
  case inner {
    [t.Name(first), t.Comma, t.DotDot, t.Name(rest)]
      | [t.Name(first), t.Comma, t.DotDot, t.Dot, t.Name(rest)]
      | [t.Name(first), t.Bar, t.Name(rest)]
      if in_list
    -> Ok(#(first, rest))
    [t.Name(first), t.Colon, t.Name(rest)]
    | [t.Name(first), t.Colon, t.Colon, t.Name(rest)] -> Ok(#(first, rest))
    _ -> Error(Nil)
  }
}

fn without_last(items) {
  list.take(items, list.length(items) - 1)
}

fn pop_each(place, subject, branches: List(Branch)) {
  let any_popped =
    list.any(branches, fn(branch) {
      result.is_ok(first_and_rest(branch.head, place))
    })
  use edits <- result.map(
    list.try_map(branches, fn(branch) {
      let Branch(head:, arrow:) = branch
      let assert [tok, ..] = head
      let edit = fn(text) { Ok(Edit(tok.start, arrow.start, text <> " ")) }
      let tokens = list.map(head, fn(tok) { tok.token })
      case tokens, first_and_rest(head, place), is_default(head) {
        [t.LeftSquare, t.RightSquare], _, _ -> edit("Error(_)")
        _, Ok(#(first, rest)), _ -> edit("Ok(" <> popped(first, rest) <> ")")
        _, _, True if any_popped -> edit("Error(_)")
        _, _, True -> edit("Ok(_)")
        _, _, _ -> Error(Nil)
      }
    }),
  )
  let subject = over(subject, "")
  [insert(subject.start, "!list_pop("), insert(subject.end, ")"), ..edits]
}

/// `{head, tail} -> { ... }`
fn record_branch(place: Place) {
  use #(open, start, subject) <- result.try(at_branch(place))
  case place.at, balanced(place.at) {
    [Tok(t.LeftBrace, ..) as first, ..], Ok(#(fields, close, rest)) -> {
      // Fields with a value to compare are only named.
      let names =
        list.filter_map(separate(fields), fn(field) {
          case field {
            [Tok(t.Name(name), ..)] -> Ok(name)
            [Tok(t.Name(_), ..), Tok(t.Colon, ..), Tok(t.Name(_), ..)] ->
              Ok(code(place, field))
            [Tok(t.Name(name), ..), ..] -> Ok(name)
            _ -> Error(Nil)
          }
        })
      let binding = "let {" <> string.join(names, ", ") <> "} = "
      let edits = case branches(place, open), rest {
        Ok(#([_], end)), [Tok(t.RightArrow, ..), ..body] ->
          case body, balanced(body) {
            [brace, ..], Ok(#(_, last, _)) -> [
              Edit(
                start.start,
                brace.end,
                binding <> code(place, subject) <> " ",
              ),
              remove(last),
              remove(end),
            ]
            _, _ -> []
          }
        _, _ -> []
      }
      Ok(Diagnostic(
        branch_rule <> ". Take the fields of a record with `let`",
        [
          Label(first.start, close.end, "this is a record and not a tag"),
          on(start, "write a `let` and no `match`"),
        ],
        Some(Write(binding <> short(place, subject, "value"))),
        edits,
      ))
    }
    _, _ -> Error(Nil)
  }
}

const default_rule =
  "the branch for all other tags is last and written `| (_) -> { ... }`"

/// `_ -> { ... }`
fn default_branch(place: Place) {
  case place.open, place.before, place.at {
    Some(Open(kind: Branches(..), ..)),
      _,
      [Tok(t.Name("true" as name), ..) as tok, Tok(t.RightArrow, ..), ..]
    | Some(Open(kind: Branches(..), ..)),
      _,
      [Tok(t.Name("false" as name), ..) as tok, Tok(t.RightArrow, ..), ..]
    -> {
      let new = string.capitalise(name) <> "(_)"
      simple(
        "a boolean is the tag `True` or `False`",
        [on(tok, "write `" <> new <> "`")],
        [replace(tok, new)],
      )
    }
    Some(Open(kind: Branches(..), ..)),
      [Tok(t.Bar, ..), ..],
      [Tok(t.Name(name), ..) as tok, Tok(t.RightArrow, ..), ..]
    | Some(Open(kind: Branches(..), ..)),
      [Tok(t.Name(name), ..) as tok, Tok(t.Bar, ..), ..],
      [Tok(t.RightArrow, ..), ..]
    -> {
      let new = "(" <> default_name(name) <> ")"
      simple(default_rule, [on(tok, "write `" <> new <> "`")], [
        replace(tok, new),
      ])
    }
    Some(Open(kind: Branches(..), ..)),
      _,
      [Tok(t.Name(name), ..) as tok, Tok(t.RightArrow, ..), ..]
    -> {
      let new = "| (" <> default_name(name) <> ")"
      simple(default_rule, [on(tok, "write `" <> new <> "`, with the `|`")], [
        replace(tok, new),
      ])
    }
    // Without the bar this was read as a call of the branch before it.
    Some(Open(kind: Branches(..), ..)),
      [
        Tok(t.RightParen, ..),
        Tok(t.Name(_), ..),
        Tok(t.LeftParen, ..) as tok,
        Tok(t.RightBrace, ..),
        ..
      ],
      [Tok(t.RightArrow, ..), ..]
    ->
      simple(default_rule, [on(tok, "write `|` before this")], [
        insert(tok.start, "| "),
      ])
    Some(Open(kind: Branches(..), inside:, ..) as open),
      [Tok(t.RightBrace, ..), ..],
      [Tok(t.Uppername(_), ..) as tok, ..]
    ->
      case top_level_bar(list.drop(inside, 1), 0), whole(open, place.at) {
        Ok(bar), Ok(#(_, close, _)) -> {
          let moved = slice(place.source, bar.start, tok.start)
          simple(
            default_rule,
            [
              on(tok, "move this branch before the `|` branch"),
              on(bar, "this is not last"),
            ],
            [
              Edit(bar.start, tok.start, ""),
              insert(close.start, string.trim_end(moved) <> "\n"),
            ],
          )
        }
        _, _ -> Error(Nil)
      }
    _, _, _ -> Error(Nil)
  }
}

fn default_name(name) {
  case name {
    "else" | "default" | "otherwise" | "other" -> "_"
    _ -> name
  }
}

fn top_level_bar(tokens, depth) {
  case tokens {
    [] -> Error(Nil)
    [tok, ..rest] ->
      case is_opener(tok), is_closer(tok), tok.token {
        True, _, _ -> top_level_bar(rest, depth + 1)
        _, True, _ -> top_level_bar(rest, depth - 1)
        _, _, t.Bar if depth == 0 -> Ok(tok)
        _, _, _ -> top_level_bar(rest, depth)
      }
  }
}

/// `| False(_) -> { ... }`
fn bar_between(place: Place) {
  let bar = case place.open, place.at, place.before {
    Some(Open(kind: Branches(..), ..)),
      [Tok(t.RightArrow, ..), ..],
      [Tok(t.Uppername(_), ..), Tok(t.Bar, ..) as bar, ..]
    -> Ok(bar)
    Some(Open(kind: Branches(..), ..)),
      [Tok(t.RightArrow, ..), ..],
      [Tok(t.RightParen, ..), ..before]
    ->
      case enclosing(before) {
        Some(Open(
          before: [Tok(t.Uppername(_), ..), Tok(t.Bar, ..) as bar, ..],
          ..,
        )) -> Ok(bar)
        _ -> Error(Nil)
      }
    _, _, _ -> Error(Nil)
  }
  use bar <- result.try(bar)
  simple(
    "a branch for a tag has no `|` before it, `|` is only for a last branch `| (_) -> { ... }`",
    [on(bar, "remove this `|`")],
    [remove_word(place, bar)],
  )
}

/// `True -> { ... }`
fn tag_branch(place: Place) {
  case place.open, place.before, place.at {
    Some(Open(kind: Branches(..), ..)),
      [Tok(t.Uppername(name), ..) as tag, ..],
      [next, ..]
      if next.token == t.RightArrow || next.token == t.LeftBrace
    -> {
      let #(written, added) = case next.token {
        t.RightArrow -> #(name <> "(_)", "(_)")
        _ -> #(name <> "(_) -> {", "(_) ->")
      }
      simple(
        "the value of a tag is always named in a branch, `True(_) -> { ... }` when it is not used",
        [on(tag, "write `" <> written <> "`")],
        [insert(tag.end, added)],
      )
    }
    _, _, _ -> Error(Nil)
  }
}

const pattern_rule =
  "a pattern only gives names to values, look inside of a value in the body"

/// `Ok(Some(x)) -> { ... }` and `Ok(5) -> { ... }`
fn nested_pattern(place: Place) {
  case place.open, place.at {
    Some(Open(kind: Value(Tok(t.Uppername(tag), ..)), ..) as open), [tok, ..] -> {
      let value = case whole(open, place.at) {
        Ok(#(inside, _, _)) -> inside
        Error(Nil) -> [tok]
      }
      use example <- result.map(inner_match(place, tok, value))
      Diagnostic(
        pattern_rule,
        [over(value, "give this value a name, it can not be matched here")],
        Some(Write(tag <> "(inner) -> {\n" <> example <> "\n}")),
        [],
      )
    }
    _, _ -> Error(Nil)
  }
}

fn inner_match(place, tok: Tok, value) {
  case tok.token {
    t.Uppername(inner) ->
      Ok(
        "  match inner {\n    "
        <> inner
        <> "(value) -> { ... }\n    | (_) -> { ... }\n  }",
      )
    t.String(_) | t.Integer(_) | t.Minus ->
      Ok(
        "  match !equal(inner, "
        <> short(place, value, "value")
        <> ") {\n    True(_) -> { ... }\n    False(_) -> { ... }\n  }",
      )
    t.LeftSquare -> {
      let #(first, rest) =
        first_and_rest(value, place) |> result.unwrap(#("head", "tail"))
      Ok(
        "  match !list_pop(inner) {\n    Ok("
        <> popped(first, rest)
        <> ") -> { ... }\n    Error(_) -> { ... }\n  }",
      )
    }
    _ -> Error(Nil)
  }
}

/// `{head: {name, age}, tail}`, `{head: Some(x)}` and `{name, ..rest}`
fn record_pattern(place: Place) {
  case place.open, place.before, place.at {
    Some(Open(kind: Fields, ..)),
      [Tok(t.Name(field), ..) as name, ..],
      [Tok(t.Colon, ..) as colon, next, ..rest]
    ->
      case next.token, rest {
        t.Uppername(upper), [Tok(t.Comma, ..), ..]
        | t.Uppername(upper), [Tok(t.RightBrace, ..), ..]
        -> Ok(lower_case(place, next, upper))
        t.LeftBrace, _ -> {
          use #(_, close, rest) <- result.try(balanced([next, ..rest]))
          let pattern = slice(place.source, next.start, close.end)
          let binding = "let " <> pattern <> " = " <> field
          simple(
            pattern_rule,
            [
              Label(
                name.start,
                close.end,
                "write `" <> field <> "` and then `" <> binding <> "`",
              ),
            ],
            case after_pattern(rest) {
              Ok(#(at, before, after)) -> [
                Edit(colon.start, close.end, ""),
                insert(at, before <> binding <> after),
              ]
              Error(Nil) -> []
            },
          )
        }
        _, _ -> {
          let value = case separate([next, ..rest]) {
            [value, ..] ->
              list.take_while(value, fn(tok) { tok.token != t.RightBrace })
            [] -> [next]
          }
          let example = case inner_match(place, next, value) {
            Ok(example) ->
              Some(Write(string.replace(example, "inner", field) |> dedent))
            Error(Nil) -> None
          }
          Ok(
            Diagnostic(
              pattern_rule,
              [over([name, colon, ..value], "write `" <> field <> "`")],
              example,
              [],
            ),
          )
        }
      }
    Some(Open(kind: Fields, ..)),
      [previous, ..],
      [Tok(t.DotDot, ..) as dots, Tok(t.Name(_), ..) as name, ..]
    ->
      simple(
        "a pattern lists only the fields that are needed, there is no `..rest`",
        [Label(dots.start, name.end, "remove this")],
        case previous.token {
          t.Comma -> [Edit(previous.start, name.end, "")]
          _ -> [Edit(dots.start, name.end, "")]
        },
      )
    _, _, _ -> Error(Nil)
  }
}

fn dedent(text) {
  string.split(text, "\n")
  |> list.map(string.drop_start(_, 2))
  |> string.join("\n")
}

/// Where a binding can go that uses the names of a pattern.
fn after_pattern(rest: List(Tok)) {
  let rest =
    list.drop_while(rest, fn(tok) {
      tok.token != t.RightArrow && tok.token != t.Equal
    })
  case rest {
    [Tok(t.RightArrow, ..), Tok(t.LeftBrace, ..) as open, ..] ->
      Ok(#(open.end, " ", " "))
    [Tok(t.Equal, ..), ..rest] -> {
      use #(value, _) <- result.try(expression(rest))
      use last <- result.map(list.last(value))
      #(last.end, "\n", "")
    }
    _ -> Error(Nil)
  }
}

// Functions and calls

/// `let x: Int = 5` and `(x: Int) -> { ... }`
fn annotation(place: Place) {
  let title = "types are found by the checker and are never written"
  let drop = fn(colon: Tok, type_: List(Tok)) {
    use last <- result.try(list.last(type_))
    simple(title, [Label(colon.start, last.end, "remove this")], [
      Edit(colon.start, last.end, ""),
    ])
  }
  case place.open, place.before, place.at {
    _,
      [Tok(t.Name(_), ..), Tok(t.Let, ..), ..],
      [Tok(t.Colon, ..) as colon, ..rest]
    -> drop(colon, list.take_while(rest, fn(tok) { tok.token != t.Equal }))
    Some(Open(kind: Parameters, ..) as open),
      [Tok(t.Name(_), ..), ..],
      [Tok(t.Colon, ..) as colon, ..]
    ->
      case whole(open, place.at) {
        Ok(#(inside, _, _)) -> {
          let after =
            list.drop_while(inside, fn(tok) { tok.start <= colon.start })
          case separate(after) {
            [type_, ..] -> drop(colon, type_)
            [] -> Error(Nil)
          }
        }
        Error(Nil) -> Error(Nil)
      }
    _, _, _ -> Error(Nil)
  }
}

/// `let add(a, b) = ...`
fn function_binding(place: Place) {
  case place.before, place.at {
    [Tok(t.Name(name), ..) as tok, Tok(t.Let, ..), ..],
      [Tok(t.LeftParen, ..) as open, ..]
    -> {
      use #(_, close, rest) <- result.try(balanced(place.at))
      let parameters = slice(place.source, open.start, close.end)
      let edits = case rest {
        [Tok(t.Equal, ..) as equal, Tok(t.LeftBrace, ..), ..] -> [
          insert(tok.end, " = "),
          replace(equal, "->"),
        ]
        [Tok(t.Equal, ..) as equal, ..rest] ->
          case expression(rest) {
            Ok(#(body, _)) -> {
              let body = over(body, "")
              [
                insert(tok.end, " = "),
                replace(equal, "->"),
                insert(body.start, "{ "),
                insert(body.end, " }"),
              ]
            }
            Error(Nil) -> []
          }
        [Tok(t.RightArrow, ..), ..] -> [insert(tok.end, " = ")]
        [Tok(t.LeftBrace, ..), ..] -> [
          insert(tok.end, " = "),
          insert(close.end, " ->"),
        ]
        _ -> []
      }
      simple(
        "a function is a value, name it with `let name = (a, b) -> { ... }`",
        [
          Label(
            tok.start,
            close.end,
            "write `" <> name <> " = " <> parameters <> " -> { ... }`",
          ),
        ],
        edits,
      )
    }
    _, _ -> Error(Nil)
  }
}

/// `let [a, ..rest] = items` and `([a, ..rest]) -> { ... }`
fn list_pattern(place: Place) {
  let is_pattern = case place.before, place.open {
    [Tok(t.Let, ..), ..], _ -> True
    [Tok(t.LeftParen, ..), ..], Some(Open(kind: Parameters, ..) as open)
    | [Tok(t.Comma, ..), ..], Some(Open(kind: Parameters, ..) as open)
    ->
      case whole(open, place.at) {
        Ok(#(_, _, [Tok(t.RightArrow, ..), ..])) -> True
        _ -> False
      }
    _, _ -> False
  }
  use <- bool.guard(!is_pattern, Error(Nil))
  case place.at, balanced(place.at) {
    [Tok(t.LeftSquare, ..) as open, ..], Ok(#(inside, close, rest)) -> {
      let #(first, tail) =
        first_and_rest([open, ..list.append(inside, [close])], place)
        |> result.unwrap(#("head", "tail"))
      let value = case rest {
        [Tok(t.Equal, ..), ..rest] ->
          expression(rest)
          |> result.map(fn(pair) { short(place, pair.0, "items") })
          |> result.unwrap("items")
        _ -> "items"
      }
      Ok(
        Diagnostic(
          "a list can be empty so it has no pattern, take it apart with `!list_pop`",
          [Label(open.start, close.end, "this can not be a pattern")],
          Some(Write(
            "match !list_pop("
            <> value
            <> ") {\n  Ok("
            <> popped(first, tail)
            <> ") -> { ... }\n  Error(_) -> { ... }\n}",
          )),
          [],
        ),
      )
    }
    _, _ -> Error(Nil)
  }
}

/// `() -> { ... }` and `f()`
fn empty_call(place: Place) {
  case place.before, place.at {
    [Tok(before, ..), ..], [Tok(t.RightArrow, ..) as arrow, ..]
      if before == t.Equal || before == t.Comma || before == t.LeftParen
    ->
      simple(
        "a function always has a parameter, write `(_) -> { ... }` and call it with `f({})`",
        [on(arrow, "write `(_) ->`")],
        [insert(arrow.start, "(_) ")],
      )
    [Tok(t.LeftParen, ..) as open, ..before],
      [Tok(t.RightParen, ..) as close, ..rest]
    -> {
      let is_pattern = case rest {
        [Tok(t.RightArrow, ..), ..]
        | [Tok(t.Equal, ..), Tok(t.UnexpectedGrapheme(">"), ..), ..] -> True
        _ -> False
      }
      let #(written, added) = case is_pattern, before {
        True, _ -> #("(_)", "_")
        False, _ -> #("({})", "{}")
      }
      simple(
        "a function always has a parameter, write `(_) -> { ... }` and call it with `f({})`",
        [Label(open.start, close.end, "write `" <> written <> "`")],
        [insert(close.start, added)],
      )
    }
    _, _ -> Error(Nil)
  }
}

/// `items[0]`
fn index(place: Place) {
  let is_index = fn(tok: Tok, previous: Option(Tok)) {
    case tok.token, previous {
      t.LeftSquare, Some(previous) ->
        previous.end == tok.start && ends_value(previous)
      _, _ -> False
    }
  }
  use place <- result.try(at_or_before(place, is_index))
  case place.at, balanced(place.at) {
    [open, ..], Ok(#(_, close, _)) ->
      Ok(no_index(place, Label(open.start, close.end, "items have no position")))
    _, _ -> Error(Nil)
  }
}

fn no_index(place: Place, label) {
  let items =
    operand_before(place.before)
    |> result.map(short(place, _, "items"))
    |> result.unwrap("items")
  Diagnostic(
    "there is no index, take the first item of a list with `!list_pop`",
    [label],
    Some(Write(
      "match !list_pop("
      <> items
      <> ") {\n  Ok({head, tail}) -> { ... }\n  Error(_) -> { ... }\n}",
    )),
    [],
  )
}

/// `True {}` and `Some "text"`
fn tag_argument(place: Place) {
  case place.before, place.at, place.open {
    _, _, Some(Open(kind: Branches(..), ..)) -> Error(Nil)
    [Tok(t.Uppername(name), ..) as tag, ..], [first, ..], _ -> {
      let is_value = case first.token {
        t.LeftBrace | t.LeftSquare | t.String(_) | t.Integer(_) | t.Name(_) ->
          !first.starts_line
        _ -> False
      }
      use <- bool.guard(!is_value, Error(Nil))
      use #(value, _) <- result.try(expression(place.at))
      let value = over(value, "")
      simple(
        "a tag is called with its value, `Ok(5)` or `True({})`",
        [
          Label(
            tag.start,
            value.end,
            "write `"
              <> name
              <> "("
              <> slice(place.source, value.start, value.end)
              <> ")`",
          ),
        ],
        [Edit(tag.end, value.start, "("), insert(value.end, ")")],
      )
    }
    _, _, _ -> Error(Nil)
  }
}

const group_rule =
  "parentheses only hold parameters and arguments, they do not group"

/// `(a)` around an expression.
fn group(place: Place) {
  let found = case place.open, place.before {
    Some(Open(kind: Parameters, bracket:, ..) as open), _ ->
      whole(open, place.at)
      |> result.map(fn(found) { #(bracket, found.0, found.1, found.2) })
    _, [Tok(t.RightParen, ..) as close, ..before] ->
      case enclosing(before) {
        Some(Open(kind: Parameters, bracket:, inside:, ..)) ->
          Ok(#(bracket, list.drop(inside, 1), close, place.at))
        _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
  use #(open, inside, close, rest) <- result.try(found)
  case rest, separate(inside) {
    [Tok(t.RightArrow, ..), ..], _ -> Error(Nil)
    [Tok(t.LeftBrace, ..) as next, ..], _ if inside != [] ->
      simple(
        "a function is `(a, b) -> { ... }`",
        [on(next, "write `->` before this")],
        [insert(next.start, "-> ")],
      )
    _, [_, _, ..] as items ->
      simple(
        "there are no tuples, use a record with a name for each field",
        [
          Label(
            open.start,
            close.end,
            "write a record, `{first: a, second: b}`",
          ),
        ],
        list.flatten([
          [replace(open, "{")],
          name_items(items),
          [replace(close, "}")],
        ]),
      )
    _, [_] ->
      simple(
        group_rule,
        [
          on(open, "remove this"),
          on(close, "and this"),
        ],
        [remove(open), remove(close)],
      )
    _, _ -> Error(Nil)
  }
}

const names = ["first", "second", "third", "fourth", "fifth", "sixth"]

fn name_items(items: List(List(Tok))) {
  let size = list.length(items) - list.length(names)
  let names = list.append(names, list.repeat("other", int.max(0, size)))
  list.zip(items, names)
  |> list.filter_map(fn(entry) {
    case entry {
      #([first, ..], name) -> Ok(insert(first.start, name <> ": "))
      _ -> Error(Nil)
    }
  })
}

const body_rule =
  "the body of a function or branch is always in braces, `Ok(value) -> { value }`"

/// `(x) { ... }`, a function without its arrow is found in `group`.
fn missing_arrow(place: Place) {
  case place.open, place.before, place.at {
    Some(Open(kind: Branches(..), ..)),
      [Tok(t.RightParen, ..), ..],
      [Tok(t.LeftBrace, ..) as next, ..]
    ->
      simple(
        "a branch is `Tag(value) -> { ... }`",
        [on(next, "write `->` before this")],
        [insert(next.start, "-> ")],
      )
    _, _, _ -> Error(Nil)
  }
}

/// `Ok(value) -> value`
fn missing_braces(place: Place) {
  case place.before, place.at {
    [Tok(t.RightArrow, ..) as arrow, ..], [first, ..]
      if first.token != t.LeftBrace
    -> {
      let body = body_after(arrow, place.at)
      let whole = over(body, "")
      let text = slice(place.source, whole.start, whole.end)
      let label = case string.length(text) > 50 || string.contains(text, "\n") {
        True ->
          on(first, "write `{` before this and `}` at the end of the body")
        False -> over(body, "write `{ " <> text <> " }`")
      }
      simple(body_rule, [label], [
        insert(whole.start, "{ "),
        insert(whole.end, " }"),
      ])
    }
    [Tok(t.RightArrow, ..) as arrow, ..], [] ->
      simple(body_rule, [on(arrow, "the body is missing")], [])
    _, _ -> Error(Nil)
  }
}

/// The tokens that are probably the body when there are no braces.
fn body_after(arrow: Tok, tokens: List(Tok)) {
  let complete = case expression(tokens) {
    Ok(#([Tok(t.Name("if"), ..)], _)) -> Error(Nil)
    Ok(#(body, [])) -> Ok(body)
    Ok(#(body, [next, ..] as rest)) ->
      case ends_body(rest) || next.starts_line {
        True -> Ok(body)
        False -> Error(Nil)
      }
    Error(Nil) -> Error(Nil)
  }
  case complete, tokens {
    Ok(body), _ -> body
    Error(Nil), [first, ..rest] -> {
      let margin = arrow.indent
      [first, ..take_body(rest, step(0, first), margin, [])]
    }
    Error(Nil), [] -> []
  }
}

fn step(depth, tok) {
  case is_opener(tok), is_closer(tok) {
    True, _ -> depth + 1
    _, True -> depth - 1
    _, _ -> depth
  }
}

fn take_body(tokens: List(Tok), depth, margin, acc) {
  case tokens {
    [] -> list.reverse(acc)
    [tok, ..rest] -> {
      let ends =
        depth == 0
        && { ends_body(tokens) || tok.starts_line && tok.indent <= margin }
      case ends {
        True -> list.reverse(acc)
        False -> take_body(rest, step(depth, tok), margin, [tok, ..acc])
      }
    }
  }
}

/// Is the next token one that follows the body of a function or branch?
fn ends_body(tokens: List(Tok)) {
  case tokens {
    [] -> True
    [Tok(t.Comma, ..), ..] | [Tok(t.Bar, ..), ..] -> True
    [Tok(t.Uppername(_), ..), ..rest] -> is_head(rest)
    [tok, ..] -> is_closer(tok)
  }
}

/// The part after the tag, `(value) ->`
fn is_head(tokens) {
  case tokens, balanced(tokens) {
    [Tok(t.LeftParen, ..), ..], Ok(#(_, _, [Tok(t.RightArrow, ..), ..])) -> True
    [Tok(t.RightArrow, ..), ..], _ -> True
    _, _ -> False
  }
}

/// `(x) -> {name: x}`
fn record_body(place: Place) {
  case place.open, place.at {
    Some(Open(kind: Body, bracket:, inside:, ..) as open), [tok, ..] -> {
      let is_record = case tok.token, list.drop(inside, 1) {
        t.Colon, [Tok(t.Name(_), ..)] -> True
        t.Comma, [first, ..] -> first.token != t.Let
        t.DotDot, [] -> True
        _, _ -> False
      }
      use <- bool.guard(!is_record, Error(Nil))
      let #(text, edits) = case whole(open, place.at) {
        Ok(#(content, close, _)) -> #(short(place, content, "..."), [
          insert(bracket.end, " {"),
          insert(close.start, "} "),
        ])
        Error(Nil) -> #("...", [])
      }
      simple(
        "a record as the body needs its own braces, `(name) -> { {name: name} }`",
        [on(bracket, "write `{ {" <> text <> "} }`")],
        edits,
      )
    }
    _, _ -> Error(Nil)
  }
}

// Lists and records

/// `...rest`
fn spread_dots(place: Place) {
  case place.before, place.at {
    [Tok(t.DotDot, ..) as dots, ..], [Tok(t.Dot, ..) as dot, ..]
      if dots.end == dot.start
    ->
      simple(
        "a spread has two dots, `[first, ..rest]`",
        [Label(dots.start, dot.end, "write `..`")],
        [remove(dot)],
      )
    _, _ -> Error(Nil)
  }
}

/// `{..record, name: value}` and `[..items, last]`
fn spread_position(place: Place) {
  use open <- result.try(option.to_result(place.open, Nil))
  let after_spread = case place.at, open.inside {
    [Tok(t.DotDot, ..), ..], [_] -> True
    _, [_, ..inside] ->
      case list.last(separate(inside)) {
        Ok([Tok(t.DotDot, ..), _, ..]) -> True
        _ -> False
      }
    _, _ -> False
  }
  use <- bool.guard(!after_spread, Error(Nil))
  use #(inside, close, _) <- result.try(whole(open, place.at))
  let items = separate(inside)
  let is_spread = fn(item: List(Tok)) {
    case item {
      [Tok(t.DotDot, ..), ..] -> True
      _ -> False
    }
  }
  let fields = list.filter(items, fn(item) { !is_spread(item) })
  use spread <- result.try(list.find(items, is_spread))
  let value = code(place, list.drop(spread, 1))
  let edit = fn(text) { [Edit(open.bracket.start, close.end, text)] }
  case open.kind, fields {
    Record, [] ->
      simple(
        "`..` copies a record to replace some of its fields, `{name: value, ..record}`",
        [Label(open.bracket.start, close.end, "write `" <> value <> "`")],
        edit(value),
      )
    Record, _ -> {
      let text =
        "{"
        <> string.join(list.map(fields, code(place, _)), ", ")
        <> ", .."
        <> value
        <> "}"
      simple(
        "`..` is only for the end, `{name: value, ..record}` or `[first, ..rest]`",
        [over(spread, spread_label(text, "..."))],
        edit(text),
      )
    }
    Items, _ -> {
      let text = append_all(place, items)
      let has_list =
        list.any(place.before, fn(tok) { tok.token == t.Name("list") })
      let title = case fields {
        [] -> "a list is only spread after other items, `[first, ..rest]`"
        _ ->
          "`..` is only for the end, `{name: value, ..record}` or `[first, ..rest]`"
      }
      simple(
        title,
        [over(spread, spread_label(text, "list.append(items, [last])"))],
        case has_list || fields == [] {
          True -> edit(text)
          False -> []
        },
      )
    }
    _, _ -> Error(Nil)
  }
}

fn spread_label(text, otherwise) {
  case string.length(text) > 80 || string.contains(text, "\n"), otherwise {
    False, _ -> "write `" <> text <> "`"
    True, "..." -> "move this to the end"
    True, _ -> "write `" <> otherwise <> "`"
  }
}

/// A list with a spread that is not at the end, using `list.append`
fn append_all(place, items: List(List(Tok))) {
  let #(plain, rest) =
    list.split_while(items, fn(item) {
      case item {
        [Tok(t.DotDot, ..), ..] -> False
        _ -> True
      }
    })
  let plain = string.join(list.map(plain, code(place, _)), ", ")
  let tail = case rest {
    [] -> ""
    [spread] -> code(place, list.drop(spread, 1))
    [spread, ..rest] ->
      "list.append("
      <> code(place, list.drop(spread, 1))
      <> ", "
      <> append_all(place, rest)
      <> ")"
  }
  case plain, tail {
    _, "" -> "[" <> plain <> "]"
    "", _ -> tail
    _, _ -> "[" <> plain <> ", .." <> tail <> "]"
  }
}

/// `let x = { let y = 1 y }` and `{"key": value}`
fn braces_group(place: Place) {
  use open <- result.try(case place.open {
    Some(Open(kind: Record, ..) as open) -> Ok(open)
    _ -> Error(Nil)
  })
  use #(inside, close, _) <- result.try(whole(open, place.at))
  let starts = case open.inside, place.at {
    [_], [first, ..] -> Ok(first)
    [_, first], _ -> Ok(first)
    _, _ -> Error(Nil)
  }
  use first <- result.try(starts)
  case first.token, inside, separate(inside) {
    t.String(key), [_, Tok(t.Colon, ..), ..], fields -> {
      let edits =
        list.filter_map(fields, fn(field) {
          case field {
            [Tok(t.String(key), ..) as tok, Tok(t.Colon, ..), ..] ->
              Ok(replace(tok, unique_field(key)))
            _ -> Error(Nil)
          }
        })
      let label = on(first, "write `" <> unique_field(key) <> "`")
      simple(
        "the names of fields have no quotes, `{name: value}`",
        [label],
        edits,
      )
    }
    _, _, [_] ->
      simple(
        "braces only hold the fields of a record or the body of a function or branch, they do not group",
        [on(open.bracket, "remove this"), on(close, "and this")],
        [remove(open.bracket), remove(close)],
      )
    t.Let, _, _ ->
      simple(
        "braces only hold the fields of a record or the body of a function or branch, they do not group",
        [on(open.bracket, "remove this"), on(close, "and this")],
        [remove(open.bracket), remove(close)],
      )
    _, _, _ -> Error(Nil)
  }
}

fn unique_field(key) {
  string.to_graphemes(snake_case(key))
  |> list.map(fn(char) {
    case string.contains("abcdefghijklmnopqrstuvwxyz0123456789_", char) {
      True -> char
      False -> "_"
    }
  })
  |> string.concat
}

/// `{1, 2}` and `{person.name, age}`
fn unnamed_fields(place: Place) {
  use open <- result.try(case place.open {
    Some(Open(kind: Record, ..) as open) -> Ok(open)
    _ -> Error(Nil)
  })
  use #(inside, _, _) <- result.try(whole(open, place.at))
  let items = separate(inside)
  let named =
    list.index_map(items, fn(item, index) {
      case item {
        [Tok(t.Name(_), ..)] | [Tok(t.DotDot, ..), ..] -> Error(Nil)
        [Tok(t.Name(_), ..), Tok(t.Colon, ..), ..] -> Error(Nil)
        _ ->
          case list.reverse(item) {
            [Tok(t.Name(field), ..), Tok(t.Dot, ..), ..] -> Ok(#(item, field))
            _ -> {
              let name =
                list.drop(names, index) |> list.first |> result.unwrap("other")
              Ok(#(item, name))
            }
          }
      }
    })
    |> list.filter_map(fn(item) { item })
  case named {
    [] -> Error(Nil)
    [#(item, name), ..] ->
      simple(
        "every field of a record has a name, `{first: 1, second: 2}`, there are no tuples",
        [
          over(
            item,
            "write `" <> name <> ": " <> short(place, item, "...") <> "`",
          ),
        ],
        list.filter_map(named, fn(entry) {
          case entry {
            #([first, ..], name) -> Ok(insert(first.start, name <> ": "))
            _ -> Error(Nil)
          }
        }),
      )
  }
}

// Builtins and effects

/// `!Exec(command)` and `!condition`
fn builtin(place: Place) {
  case place.before, place.at {
    [Tok(t.Bang, ..) as bang, ..], [Tok(t.Uppername(name), ..) as next, ..] ->
      simple(
        "`!` starts the name of a builtin, effects use `perform Name(value)`",
        [Label(bang.start, next.end, "write `perform " <> name <> "`")],
        [replace(bang, "perform ")],
      )
    [Tok(t.Bang, ..) as bang, ..], [next, ..] ->
      case next.token {
        t.LeftParen | t.Bang ->
          Ok(
            Diagnostic(
              "`!` starts the name of a builtin, it does not mean not",
              [on(bang, "choose the other branch for the opposite")],
              Some(Write(
                "match condition {\n  True(_) -> { ... }\n  False(_) -> { ... }\n}",
              )),
              [],
            ),
          )
        _ ->
          simple(
            "`!` starts the name of a builtin, `!int_add(1, 2)`",
            [on(bang, "remove this")],
            [remove_word(place, bang)],
          )
      }
    _, _ -> Error(Nil)
  }
}

/// `perform !string_append(a, b)` and `perform log`
fn effect(place: Place) {
  case place.before, place.at {
    [Tok(t.Perform, ..) as perform, ..], [Tok(t.Bang, ..), ..] ->
      simple(
        "`perform` is only for effects, call builtins and functions directly",
        [on(perform, "remove this")],
        [remove_word(place, perform)],
      )
    [Tok(t.Perform, ..) as perform, ..], [Tok(t.Name(name), ..) as next, ..] -> {
      let effect =
        string.split(name, "_") |> list.map(string.capitalise) |> string.concat
      simple(
        "the name of an effect starts with a capital letter, call functions without `perform`",
        [
          Label(
            perform.start,
            next.end,
            "write `perform "
              <> effect
              <> "` for the effect or `"
              <> name
              <> "` for a function",
          ),
        ],
        [],
      )
    }
    _, _ -> Error(Nil)
  }
}

fn handler(place: Place) {
  case place.before, place.at {
    [Tok(t.Handle, ..) as handle, ..], [Tok(t.Perform, ..), ..] ->
      simple(
        "`handle` answers effects in the program, `perform` alone asks the computer",
        [on(handle, "remove this")],
        [remove_word(place, handle)],
      )
    [Tok(t.Handle, ..) as handle, ..], _ ->
      Ok(
        Diagnostic(
          "`handle` has the name of one effect, and is called with the handler and then a function to run",
          [on(handle, "write the name of the effect after this")],
          Some(Write(
            "handle Log((message, resume) -> { resume({}) }, (_) -> { ... })",
          )),
          [],
        ),
      )
    _, _ -> Error(Nil)
  }
}

// Brackets

const bracket_rule = "a bracket is not closed"

/// A bracket is open at the end, or something follows that can not be inside it.
fn missing_brackets(place: Place) {
  use open <- result.try(option.to_result(place.open, Nil))
  case place.at, place.before {
    [], _ ->
      case misaligned(place) {
        Ok(#(open, after)) -> Ok(close_before(after, [open]))
        Error(Nil) ->
          case place.before {
            [last, ..] -> Ok(close_before(last, all_open(place.open, [])))
            [] -> Error(Nil)
          }
      }
    [tok, ..], [last, ..] ->
      case is_closer(tok), tok.token {
        True, _ -> {
          let text = t.to_string(tok.token)
          case closer(open.bracket) == text {
            True -> Error(Nil)
            False -> {
              let #(inner, rest) =
                list.split_while(all_open(place.open, []), fn(open: Tok) {
                  closer(open) != text
                })
              case rest {
                [] -> Error(Nil)
                _ ->
                  case closes(place.at, all_open(place.open, [])) {
                    True ->
                      simple(
                        "a bracket closes nothing",
                        [
                          on(tok, "remove this `" <> text <> "`"),
                          on(
                            open.bracket,
                            "this is closed with `"
                              <> closer(open.bracket)
                              <> "`",
                          ),
                        ],
                        [remove(tok)],
                      )
                    False -> Ok(close_before(last, inner))
                  }
              }
            }
          }
        }
        // The body of a function can have bindings but nothing else can.
        _, t.Let -> {
          let only_bracket = list.length(open.inside) == 1
          let inner = open_before_let(tok, place.open, [])
          case only_bracket, inner {
            True, _ | _, [] -> Error(Nil)
            False, _ -> Ok(close_before(last, inner))
          }
        }
        _, _ -> Error(Nil)
      }
    _, _ -> Error(Nil)
  }
}

/// Without the first token the rest closes every open bracket.
fn closes(at: List(Tok), open: List(Tok)) {
  do_closes(list.drop(at, 1), list.map(open, closer))
}

fn do_closes(at: List(Tok), closers) {
  case at, closers {
    [], [] -> True
    [], _ -> False
    [tok, ..rest], _ ->
      case is_opener(tok), is_closer(tok), closers {
        True, _, _ -> do_closes(rest, [closer(tok), ..closers])
        _, True, [expected, ..closers] ->
          expected == t.to_string(tok.token) && do_closes(rest, closers)
        _, True, [] -> False
        _, _, _ -> do_closes(rest, closers)
      }
  }
}

/// The brackets that are open, the nearest is first.
fn all_open(open: Option(Open), acc) {
  case open {
    Some(Open(bracket:, before:, ..)) ->
      all_open(enclosing(before), [bracket, ..acc])
    None -> list.reverse(acc)
  }
}

/// The brackets to close so that a `let` is in the body of a function or at the top.
fn open_before_let(tok: Tok, open: Option(Open), acc) {
  case open {
    Some(Open(kind:, bracket:, before:, ..)) -> {
      let outside = tok.starts_line && tok.indent <= bracket.indent
      case kind, outside {
        Body, False -> list.reverse(acc)
        _, _ -> open_before_let(tok, enclosing(before), [bracket, ..acc])
      }
    }
    None -> list.reverse(acc)
  }
}

fn close_before(last: Tok, open: List(Tok)) {
  let text = list.map(open, closer) |> string.concat
  let labels = case open {
    [inner, ..] -> [on(inner, "this is not closed")]
    [] -> []
  }
  Diagnostic(
    bracket_rule,
    [Label(last.start, last.end, "write `" <> text <> "` after this"), ..labels],
    None,
    [insert(last.end, text)],
  )
}

/// A closing bracket at the start of a line with less space than the line of its opening
/// bracket probably belongs to another one.
fn misaligned(place: Place) {
  do_misaligned(list.reverse(place.before), [], None)
}

fn do_misaligned(tokens: List(Tok), open: List(Tok), previous: Option(Tok)) {
  case tokens {
    [] -> Error(Nil)
    [tok, ..rest] ->
      case is_opener(tok), is_closer(tok), open {
        True, _, _ -> do_misaligned(rest, [tok, ..open], Some(tok))
        _, True, [opened, ..outer] -> {
          let early = tok.starts_line && tok.indent < opened.indent
          case early, previous {
            True, Some(previous) -> Ok(#(opened, previous))
            _, _ -> do_misaligned(rest, outer, Some(tok))
          }
        }
        _, _, _ -> do_misaligned(rest, open, Some(tok))
      }
  }
}

/// A closing bracket with nothing to close.
fn extra_bracket(place: Place) {
  case place.at, place.before {
    [tok, ..rest], [previous, ..] -> {
      let opens = list.map(all_open(place.open, []), closer)
      let in_match = case place.open {
        Some(Open(kind: Branches(..), ..)) -> True
        _ -> False
      }
      let is_branch = case tok.token {
        t.Uppername(_) -> is_head(rest)
        t.Bar -> is_head(rest)
        _ -> False
      }
      case is_closer(tok), is_branch && !in_match, previous.token {
        True, _, _ ->
          case list.contains(opens, t.to_string(tok.token)) {
            True -> Error(Nil)
            False ->
              simple(
                "a bracket closes nothing",
                [on(tok, "remove this, every bracket before it is closed")],
                [remove(tok)],
              )
          }
        _, True, t.RightBrace ->
          simple(
            "a bracket closes too much",
            [
              on(previous, "remove this, it closes the `match`"),
              on(tok, "this branch is not in a `match`"),
            ],
            [remove(previous)],
          )
        _, _, _ -> Error(Nil)
      }
    }
    _, _ -> Error(Nil)
  }
}

// Order of expressions

/// A program or body that stops after a `let`.
fn ends_with_binding(place: Place) {
  let title =
    "a program and every body ends with an expression, this is its value"
  let is_end = case place.at, place.open {
    [], None -> True
    [Tok(t.RightBrace, ..), ..], Some(Open(kind: Body, ..)) -> True
    _, _ -> False
  }
  use <- bool.guard(!is_end, Error(Nil))
  let content = case place.open {
    None -> list.reverse(place.before)
    Some(open) -> list.drop(open.inside, 1)
  }
  case last_binding(content, 0, None), place.before {
    Some(#(tok, name)), [last, ..] ->
      case last.token, name {
        t.Equal, _ -> simple(title, [on(last, "write a value after this")], [])
        _, "" ->
          simple(title, [on(tok, "write an expression after this binding")], [])
        _, _ ->
          simple(
            title,
            [
              on(
                tok,
                "nothing uses this, end with an expression such as `"
                  <> name
                  <> "`",
              ),
            ],
            [insert(last.end, "\n" <> name)],
          )
      }
    _, [last, ..] ->
      simple(title, [on(last, "write an expression after this")], [])
    _, [] -> simple(title, [Label(0, 0, "write an expression")], [])
  }
}

fn last_binding(tokens: List(Tok), depth, found) {
  case tokens {
    [] -> found
    [Tok(t.Let, ..) as tok, next, ..rest] if depth == 0 -> {
      let name = case next.token {
        t.Name(name) -> name
        _ -> ""
      }
      last_binding([next, ..rest], depth, Some(#(tok, name)))
    }
    [tok, ..rest] -> last_binding(rest, step(depth, tok), found)
  }
}

/// `work({})` followed by more of the program.
fn unused_expression(place: Place) {
  let content = case place.open {
    None -> list.reverse(place.before)
    Some(Open(kind: Body, inside:, ..)) -> list.drop(inside, 1)
    _ -> []
  }
  let is_start = case place.at {
    [tok, ..] ->
      case tok.token {
        t.Let
        | t.Match
        | t.Perform
        | t.Handle
        | t.Bang
        | t.Name(_)
        | t.Uppername(_) -> True
        t.LeftBrace | t.LeftSquare | t.String(_) | t.Integer(_) ->
          tok.starts_line
        _ -> False
      }
    [] -> False
  }
  use <- bool.guard(!is_start || content == [], Error(Nil))
  use #(expression, _) <- result.try(parse(content))
  let start = parser.last_expression(expression)
  let assert [next, ..] = place.at
  use first <- result.try(list.find(content, fn(tok) { tok.start >= start }))
  let value =
    list.filter(content, fn(tok) { tok.start >= start })
    |> over("write `let _ = ` before this, or remove it")
  let value = case
    string.contains(slice(place.source, value.start, value.end), "\n")
  {
    True -> Label(..value, end: first.end)
    False -> value
  }
  simple(
    "only the last expression of a program or body is its value, the ones before it need a name",
    [value, on(next, "the program continues here")],
    [insert(first.start, "let _ = ")],
  )
}

// Everything else

fn other(reason, place: Place) {
  let #(title, example) = case reason {
    parser.UnexpectedToken(..)
    | parser.TrailingTokens(..)
    | parser.UnclosedFunctionBody(..) -> #(expected(place), None)
    _ -> #(debug.describe(reason) |> without_position, Some(debug.hint(reason)))
  }
  let labels = case place.at, place.before {
    [tok, ..], _ -> {
      let text = slice(place.source, tok.start, tok.end)
      let text = case string.length(text) < 30 {
        True -> "`" <> text <> "` is not expected here"
        False -> "this is not expected here"
      }
      [on(tok, option.unwrap(example, text))]
    }
    [], [last, ..] -> [on(last, "the program stops after this")]
    [], [] -> [Label(0, 0, "the program is empty")]
  }
  let labels = case place.open {
    Some(Open(bracket:, ..)) ->
      list.append(labels, [on(bracket, "inside of this")])
    None -> labels
  }
  Diagnostic(title:, labels:, help: None, edits: [])
}

fn without_position(text) {
  case string.split_once(text, " at position ") {
    Ok(#(text, _)) -> text
    Error(Nil) -> text
  }
}

fn expected(place: Place) {
  case option.map(place.open, fn(open) { open.kind }) {
    Some(Body) ->
      "a body is `let` bindings followed by one expression and then `}`"
    Some(Branches(..)) -> branch_rule
    Some(Record) -> "a record is `{name: value, other: value}`"
    Some(Fields) ->
      "a pattern for a record is `{name, other}` or `{name: new_name}`"
    Some(Items) | Some(Index) -> "a list is `[1, 2, 3]` or `[first, ..rest]`"
    Some(Arguments) -> "a call is `name(first, second)`"
    Some(Parameters) ->
      "the parameters of a function are names, `(first, second) -> { ... }`"
    Some(Value(_)) -> pattern_rule
    None -> "a program is `let` bindings followed by one expression"
  }
}
