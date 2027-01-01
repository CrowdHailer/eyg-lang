import eyg/parser/parser
import eyg/parser/token as t
import gleam/int
import gleam/string

pub fn describe(reason) {
  case reason {
    parser.UnexpectedToken(token:, position:) ->
      "unexpected `"
      <> t.to_string(token)
      <> "` at position "
      <> int.to_string(position)
    parser.UnexpectEnd -> "unexpected end of input"
    parser.InvalidCharacter(char:, position:) ->
      "invalid character '"
      <> char
      <> "' at position "
      <> int.to_string(position)
    parser.UnterminatedStringLiteral(position:) ->
      "unterminated string literal at position " <> int.to_string(position)
    parser.InvalidEscapeSequence(escape_char:, position:) ->
      "invalid escape sequence `\\"
      <> escape_char
      <> "` in string at position "
      <> int.to_string(position)
    parser.IntegerLiteralOutOfRange(raw:, position:) ->
      "integer literal `"
      <> raw
      <> "` is out of range at position "
      <> int.to_string(position)
    parser.MissingEquals(position:) ->
      "expected `=` after let binding name at position "
      <> int.to_string(position)
    parser.MissingArrow(position:) ->
      "expected `->` followed by `{` in function definition at position "
      <> int.to_string(position)
    parser.UnclosedFunctionBody(open_at:) ->
      "unclosed function body — expected `}` to close the `{` opened at position "
      <> int.to_string(open_at)
    parser.ExpectedEffectName(keyword:, position:) ->
      "expected an uppercase effect name after `"
      <> keyword
      <> "` at position "
      <> int.to_string(position)
    parser.ExpectedBuiltinName(position:) ->
      "expected a builtin identifier after `!` at position "
      <> int.to_string(position)
    parser.InvalidCidReference(position:) ->
      "invalid content identifier (CID) at position " <> int.to_string(position)
    parser.InvalidReleaseVersion(position:) ->
      "expected an integer release version after `:` at position "
      <> int.to_string(position)
    parser.InvalidImportPath(position:) ->
      "expected a string path after `import` at position "
      <> int.to_string(position)
    parser.TrailingTokens(token:, position:) -> {
      let token_str = case token {
        t.UnexpectedGrapheme(raw) -> string.slice(raw, 0, 1)
        _ -> t.to_string(token)
      }
      "unexpected `"
      <> token_str
      <> "` at position "
      <> int.to_string(position)
      <> " — the expression is complete but there are leftover tokens"
    }
  }
}

pub fn hint(reason) {
  case reason {
    parser.UnexpectedToken(token:, ..) -> unexpected(token)
    parser.UnexpectEnd ->
      "close every `(`, `{` and `[`, and end with an expression after the last `let`"
    parser.InvalidCharacter(char:, ..) -> character(char)
    parser.UnterminatedStringLiteral(..) ->
      "close the string with a double-quote `\"`"
    parser.InvalidEscapeSequence(..) ->
      "valid escapes are \\n (newline), \\t (tab), \\r (carriage return), \\\" (quote), \\\\ (backslash)"
    parser.IntegerLiteralOutOfRange(..) ->
      "on the JavaScript target integers must be within the safe range (-(2^53-1) to 2^53-1)"
    parser.MissingEquals(..) ->
      "let bindings use the form `let name = expression`, names are lower snake_case such as `star_count`"
    parser.MissingArrow(..) ->
      "the body of a function or branch is always in braces, `(arg) -> { body }` or `Ok(value) -> { body }`"
    parser.UnclosedFunctionBody(..) ->
      "a body is any `let` bindings and then one expression, a record as the body needs its own braces `(x) -> { {name: x} }`"
    parser.ExpectedEffectName(keyword:, ..) ->
      "effect names must start with an uppercase letter, e.g. `"
      <> keyword
      <> " Log`"
    parser.ExpectedBuiltinName(..) ->
      "`!` starts the name of a builtin, e.g. `!int_add(1, 2)`, effects use `perform Name(value)`"
    parser.InvalidCidReference(..) ->
      "CID references use a valid base32-encoded CID, e.g. `#bafyreig...`"
    parser.InvalidReleaseVersion(..) ->
      "pin a release with `@package:N` (e.g. `@standard:3`) or omit `:` to track the latest"
    parser.InvalidImportPath(..) ->
      "import paths must be string literals, e.g. `import \"./module.eyg.json\"`"
    parser.TrailingTokens(token:, ..) -> {
      case token {
        t.Let ->
          "the previous expression already completed the block. If you meant the block to continue, bind that expression to `let _ = ...` first."
        t.RightBrace | t.RightParen | t.RightSquare ->
          "remove it, everything before it is already closed"
        t.UnexpectedGrapheme(_) ->
          "EYG uses function calls for operations (e.g. !int_add(a, b)), not infix operators"
        _ ->
          "only the last expression is the result, name the ones before it with `let`"
      }
    }
  }
}

/// What to write instead when a token is found in the wrong place.
fn unexpected(token) {
  case token {
    t.RightArrow ->
      "branches are `Tag(value) -> { body }` with nothing between them, `|` is only for a last branch for all other tags `| (_) -> { body }`"
    t.Name(_) ->
      "a branch starts with a tag, a last branch for all other tags is `| (_) -> { body }`. Separate items, fields and arguments with `,`"
    t.String(_) | t.Integer(_) ->
      "`match` only works on tags, compare values with `match !equal(a, b) { True(_) -> { ... } False(_) -> { ... } }`"
    t.LeftSquare ->
      "lists have no patterns or index, take one apart with `match !list_pop(items) { Ok({head, tail}) -> { ... } Error(_) -> { ... } }`"
    t.LeftBrace ->
      "`match` only works on tags, take the fields of a record with `let {name, age} = person`"
    t.Uppername(_) ->
      "only tags have capital letters, the names of variables, fields and parameters are lower snake_case such as `star_count`"
    t.LeftParen | t.Bang ->
      "parentheses only hold parameters and arguments, name a part of an expression with `let` instead of grouping it"
    t.RightParen ->
      "functions have at least one parameter `(_) -> { body }` and are called with at least one argument `f({})`"
    t.Comma | t.DotDot ->
      "`..` is only for the end of a list or record, `[first, ..rest]` or `{name: value, ..record}`"
    t.Colon ->
      "`:` gives a field another name `{head: first}`, a field is never compared or taken apart in a pattern"
    t.Let | t.Match ->
      "a block of `let` bindings is the body of a function or branch, `{` anywhere else starts a record"
    t.Todo | t.Perform | t.Handle | t.Deep | t.Import ->
      "`"
      <> t.to_string(token)
      <> "` is a keyword, choose another name for a variable, field or parameter"
    t.RightBrace | t.RightSquare ->
      "check that an expression comes before it and that every bracket is closed once"
    t.Equal -> "`=` is only for `let name = value`, compare with `!equal(a, b)`"
    t.Dot -> "`.` is only for the field of a record, `person.name`"
    t.Bar ->
      "`|` is only for a last branch for all other tags, `| (_) -> { body }`"
    t.UnexpectedGrapheme(char) -> character(char)
    _ -> "remove it, or write an expression here"
  }
}

fn character(char) {
  case string.slice(char, 0, 1) {
    ";" -> "remove it, bindings are written on separate lines"
    "+" ->
      "there are no operators, use `!int_add(a, b)` or `!string_append(a, b)`"
    "*" | "/" | "%" ->
      "there are no operators, use `!int_multiply(a, b)` or `!int_divide(a, b)`"
    "<" | ">" ->
      "there are no operators, use `match !int_compare(a, b) { Lt(_) -> { ... } Eq(_) -> { ... } Gt(_) -> { ... } }`"
    "&" | "?" ->
      "there are no operators, use `match` on a `True({})` or `False({})` value"
    "'" | "`" -> "text is written with double quotes, `\"hello\"`"
    "\\" ->
      "remove it, `\\` is only used inside text. Lines are separated by real line breaks"
    _ -> "remove or replace this character, EYG does not use it"
  }
}
