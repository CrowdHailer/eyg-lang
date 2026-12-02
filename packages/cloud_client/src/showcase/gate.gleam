//// Run a program with every effect it performs stopped at a gate.
////
//// The rule for the effect decides what happens: it passes, gets a made up reply, or is denied.
//// The showcase stands in for a computer, an effect that passes gets the reply a computer could give
//// but nothing on any real computer is read, written or sent.

import eyg/interpreter/break
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import eyg/parser
import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/option
import gleam/string
import showcase/model.{type Rule, Deny, Mock, Pass}

/// An effect the program performed and what the gate did with it.
pub type Step {
  Step(label: String, argument: String, rule: Rule, reply: String)
}

pub type Outcome {
  /// The program finished with a value.
  Returned(String)
  /// The program could not go on.
  Stopped(String)
  /// The program has no meaning yet.
  Unparsed(String)
}

pub type Trace {
  Trace(steps: List(Step), outcome: Outcome, printed: List(String))
}

/// Run code, asking `rule` what to do with each effect.
pub fn run(code: String, rule: fn(String) -> Rule) -> Trace {
  case parser.all_from_string(code) {
    Error(reason) ->
      Trace(
        [],
        Unparsed(
          parser.format_error(reason, code)
          |> string.split("\n")
          |> list.first
          |> option.from_result
          |> option.unwrap("could not parse"),
        ),
        [],
      )
    Ok(source) -> loop(expression.execute(source, []), rule, [], [], 0)
  }
}

fn loop(result, rule, steps, printed, count) -> Trace {
  case result {
    Ok(value) -> Trace(list.reverse(steps), Returned(line(value)), printed)
    Error(#(break.UnhandledEffect(label, lift), _, env, k)) if count < 50 -> {
      let chosen = rule(label)
      let reply = reply(label, lift, chosen, count)
      let printed = case label, chosen, lift {
        "StandardOut", Pass, v.String(text) -> list.append(printed, [text])
        _, _, _ -> printed
      }
      let step = Step(label, line(lift), chosen, line(reply))
      loop(
        expression.resume(reply, env, k),
        rule,
        [step, ..steps],
        printed,
        count + 1,
      )
    }
    Error(#(reason, _, _, _)) ->
      Trace(
        list.reverse(steps),
        Stopped(simple_debug.describe(reason)),
        printed,
      )
  }
}

/// A value standing in for an effect's argument, when a reply does not depend on it.
pub fn empty() {
  v.unit()
}

/// A value on one line, however long.
/// Binaries are shown by their size, their base64 contents say nothing at a glance.
pub fn line(value) -> String {
  let rendered = simple_debug.render(value, 100_000)
  case string.split(rendered, "Binary(") {
    [first, ..rest] ->
      list.fold(rest, first, fn(out, piece) {
        case string.split_once(piece, " bytes): ") {
          Ok(#(size, after)) ->
            out <> "<" <> size <> " bytes>" <> drop_base64(after)
          Error(Nil) -> out <> "Binary(" <> piece
        }
      })
    [] -> rendered
  }
}

fn drop_base64(s: String) -> String {
  case string.pop_grapheme(s) {
    Ok(#(c, rest)) ->
      case c {
        "," | "}" | ")" | "]" | " " -> s
        _ -> drop_base64(rest)
      }
    Error(Nil) -> ""
  }
}

fn binary(text: String) {
  v.Binary(bit_array.from_string(text))
}

fn record(fields) {
  v.Record(dict.from_list(fields))
}

/// The reply to an effect under a rule.
/// Denied effects that can fail get an error, the program decides what to do next.
pub fn reply(label: String, lift, rule: Rule, count: Int) {
  case rule, label {
    Pass, "StandardOut" | Pass, "StandardError" | Pass, "Sleep" -> v.unit()
    Pass, "Now" -> v.Integer(1_764_633_600_000 + count * 1000)
    Pass, "Random" ->
      case lift {
        v.Integer(max) if max > 0 -> v.Integer({ count * 7 + 3 } % max)
        _ -> v.Integer(0)
      }
    Pass, "Flip" -> v.bool(count % 2 == 0)
    Pass, "ReadFile" -> v.ok(binary("# today\n- try the cloud\n"))
    Pass, "WriteFile" | Pass, "AppendFile" | Pass, "DeleteFile" ->
      v.ok(v.unit())
    Pass, "MakeDirectory" -> v.ok(v.unit())
    Pass, "ReadDirectory" -> v.ok(v.LinkedList([]))
    Pass, "Env" -> v.some(v.String("ghp_example"))
    Pass, "Fetch" ->
      v.ok(
        record([
          #("status", v.Integer(200)),
          #("headers", v.LinkedList([])),
          #("body", binary("{\"ok\": true}")),
        ]),
      )
    Mock, "Now" -> v.Integer(0)
    Mock, "Random" -> v.Integer(0)
    Mock, "Flip" -> v.false()
    Mock, "ReadFile" -> v.ok(binary(""))
    Mock, "ReadDirectory" -> v.ok(v.LinkedList([]))
    Mock, "Env" -> v.some(v.String("mock"))
    Mock, "Fetch" ->
      v.ok(
        record([
          #("status", v.Integer(200)),
          #("headers", v.LinkedList([])),
          #("body", binary("")),
        ]),
      )
    Mock, "WriteFile"
    | Mock, "AppendFile"
    | Mock, "DeleteFile"
    | Mock, "MakeDirectory"
    -> v.ok(v.unit())
    Deny, "Env" -> v.none()
    Deny, _ ->
      case list.contains(model.fallible, label) {
        True -> v.error(v.String("denied by your policy"))
        False -> v.unit()
      }
    _, _ -> v.unit()
  }
}

pub fn describe_count(n: Int, word: String) -> String {
  int.to_string(n)
  <> " "
  <> word
  <> case n {
    1 -> ""
    _ -> "s"
  }
}
