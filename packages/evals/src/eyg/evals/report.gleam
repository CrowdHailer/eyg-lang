//// Keep the result of attempts as lines of JSON and compare them.
////
//// What a prompt costs is all that was spent, failures included, divided by the tasks that
//// were solved. So giving up early does not look cheap and a slow success does not look good.

import eyg/evals/attempt.{type Attempt}
import eyg/evals/grade
import gleam/dict
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import overlay/llm/stream

pub type Row {
  Row(
    model: String,
    prompt: String,
    architecture: String,
    task: String,
    sample: Int,
    verdict: String,
    loops: List(Loop),
    input: Int,
    output: Int,
    detail: String,
    code: String,
  )
}

/// The verdict of one program, the start of its error and the tokens used to write it.
pub type Loop {
  Loop(verdict: String, input: Int, output: Int, detail: String)
}

pub fn row(model, prompt, architecture, task, sample, attempt: Attempt) -> Row {
  let attempt.Attempt(verdict:, code:, loops:, usage:) = attempt
  let stream.Usage(input:, output:) = usage
  let loops =
    list.map(loops, fn(loop) {
      let attempt.Loop(verdict, stream.Usage(input:, output:)) = loop
      let detail = grade.shorten(grade.detail(verdict), 200)
      Loop(verdict: grade.label(verdict), input:, output:, detail:)
    })
  let detail = grade.shorten(grade.detail(verdict), 1500)
  Row(
    model:,
    prompt:,
    architecture:,
    task:,
    sample:,
    verdict: grade.label(verdict),
    loops:,
    input:,
    output:,
    detail:,
    code:,
  )
}

pub fn encode(row: Row) -> String {
  json.object([
    #("model", json.string(row.model)),
    #("prompt", json.string(row.prompt)),
    #("architecture", json.string(row.architecture)),
    #("task", json.string(row.task)),
    #("sample", json.int(row.sample)),
    #("verdict", json.string(row.verdict)),
    #("loops", json.array(row.loops, encode_loop)),
    #("input", json.int(row.input)),
    #("output", json.int(row.output)),
    #("detail", json.string(row.detail)),
    #("code", json.string(row.code)),
  ])
  |> json.to_string
}

fn encode_loop(loop) {
  let Loop(verdict:, input:, output:, detail:) = loop
  json.object([
    #("verdict", json.string(verdict)),
    #("input", json.int(input)),
    #("output", json.int(output)),
    #("detail", json.string(detail)),
  ])
}

fn loop_decoder() {
  use verdict <- decode.field("verdict", decode.string)
  use input <- decode.field("input", decode.int)
  use output <- decode.field("output", decode.int)
  use detail <- decode.field("detail", decode.string)
  decode.success(Loop(verdict:, input:, output:, detail:))
}

pub fn decoder() {
  use model <- decode.field("model", decode.string)
  use prompt <- decode.field("prompt", decode.string)
  use architecture <- decode.field("architecture", decode.string)
  use task <- decode.field("task", decode.string)
  use sample <- decode.field("sample", decode.int)
  use verdict <- decode.field("verdict", decode.string)
  use loops <- decode.field("loops", decode.list(loop_decoder()))
  use input <- decode.field("input", decode.int)
  use output <- decode.field("output", decode.int)
  use detail <- decode.field("detail", decode.string)
  use code <- decode.field("code", decode.string)
  decode.success(Row(
    model:,
    prompt:,
    architecture:,
    task:,
    sample:,
    verdict:,
    loops:,
    input:,
    output:,
    detail:,
    code:,
  ))
}

pub fn read(text: String) -> Result(List(Row), json.DecodeError) {
  string.split(text, "\n")
  |> list.filter(fn(line) { line != "" })
  |> list.try_map(json.parse(_, decoder()))
}

/// The score of every model and prompt. The cost of a solved task is in the last columns.
pub fn table(rows: List(Row)) -> String {
  let tiers = list.map(rows, tier) |> list.unique |> list.sort(string.compare)
  let header =
    list.flatten([
      ["model", "prompt", "how"],
      tiers,
      ["all", "loops", "output", "tokens", "lost"],
    ])
  let lines =
    list.map(groups(rows), fn(group) {
      let #(#(model, prompt, how), rows) = group
      let scores =
        list.map(tiers, fn(name) {
          score(list.filter(rows, fn(row) { tier(row) == name }))
        })
      let answers = list.filter(rows, answered)
      let cost = fn(measure) {
        case cost(answers, measure) {
          Ok(cost) -> shorten(cost)
          Error(Nil) -> "-"
        }
      }
      let lost = list.length(rows) - list.length(answers)
      list.flatten([
        [model, prompt, how],
        scores,
        [score(rows), cost(loops), cost(output), cost(tokens)],
        [int.to_string(lost)],
      ])
    })
  align([header, ..lines])
}

fn groups(rows: List(Row)) {
  let key = fn(row: Row) { #(row.model, row.prompt, row.architecture) }
  use group <- list.map(list.map(rows, key) |> list.unique)
  #(group, list.filter(rows, fn(row) { key(row) == group }))
}

/// A reply without a program is also a turn that did not solve the task.
fn loops(row: Row) {
  int.max(list.length(row.loops), 1)
}

fn output(row: Row) {
  row.output
}

fn tokens(row: Row) {
  row.input + row.output
}

/// Everything that was spent for each attempt that passed.
pub fn cost(rows: List(Row), measure: fn(Row) -> Int) -> Result(Float, Nil) {
  let spent = list.fold(rows, 0, fn(total, row) { total + measure(row) })
  case list.count(rows, passed) {
    0 -> Error(Nil)
    solved -> Ok(int.to_float(spent) /. int.to_float(solved))
  }
}

/// The cost of each prompt as a part of the cost of the first prompt, less than 1 is better.
/// Only tasks that were done with both are used and every task has the same weight.
/// The interval has 95% of the results for other choices of the same number of tasks, there
/// is no evidence for a difference when 1 is within it.
pub fn comparison(rows: List(Row)) -> String {
  let groups = groups(list.filter(rows, answered))
  let lines =
    list.flat_map(groups, fn(group) {
      let #(#(model, prompt, how), rows) = group
      case list.find(groups, fn(g) { g.0.0 == model && g.0.2 == how }) {
        Ok(#(#(_, base, _), base_rows)) if base != prompt -> {
          let pairs = matched(base_rows, rows)
          let ratio = fn(measure) { describe(ratio(pairs, measure)) }
          let count = int.to_string(list.length(pairs))
          [
            [model, prompt <> " / " <> base, how, count, ratio(loops)],
            [ratio(output), ratio(tokens)],
          ]
          |> list.flatten
          |> list.wrap
        }
        _ -> []
      }
    })
  case lines {
    [] -> ""
    _ ->
      align([
        ["model", "compare", "how", "tasks", "loops", "output", "tokens"],
        ..lines
      ])
  }
}

/// The attempts for each task that has been done with both prompts.
fn matched(base: List(Row), other: List(Row)) -> List(#(List(Row), List(Row))) {
  list.map(base, fn(row) { row.task })
  |> list.unique
  |> list.filter_map(fn(task) {
    let of = list.filter(_, fn(row: Row) { row.task == task })
    case of(base), of(other) {
      _, [] -> Error(Nil)
      base, other -> Ok(#(base, other))
    }
  })
}

pub type Ratio {
  Ratio(value: Float, low: Float, high: Float)
}

pub fn ratio(
  pairs: List(#(List(Row), List(Row))),
  measure: fn(Row) -> Int,
) -> Result(Ratio, Nil) {
  let tasks = list.map(pairs, weigh(_, measure))
  use value <- result.map(divide(tasks))
  let choices = index(tasks)
  let count = dict.size(choices)
  let #(_, samples) =
    list.map_fold(list.repeat(Nil, 1000), 1, fn(seed, _) {
      let #(seed, sample) =
        list.map_fold(tasks, seed, fn(seed, _) {
          let seed = seed * 48_271 % 2_147_483_647
          let assert Ok(task) = dict.get(choices, seed % count)
          #(seed, task)
        })
      #(seed, divide(sample))
    })
  let samples = result.values(samples) |> list.sort(float.compare) |> index
  let at = fn(position) {
    dict.get(samples, dict.size(samples) * position / 1000)
    |> result.unwrap(value)
  }
  Ratio(value:, low: at(25), high: at(975))
}

type Weighed {
  Weighed(base: Float, base_solved: Int, other: Float, other_solved: Int)
}

/// Measure a task by its own average, otherwise one large task decides the result.
fn weigh(pair, measure) {
  let #(base, other) = pair
  let sum = fn(rows) {
    list.fold(rows, 0, fn(total, row) { total + measure(row) }) |> int.to_float
  }
  let count = int.to_float(list.length(base) + list.length(other))
  let average = float.max({ sum(base) +. sum(other) } /. count, 1.0)
  Weighed(
    base: sum(base) /. average,
    base_solved: list.count(base, passed),
    other: sum(other) /. average,
    other_solved: list.count(other, passed),
  )
}

fn divide(tasks) {
  let Weighed(base:, base_solved:, other:, other_solved:) =
    list.fold(tasks, Weighed(0.0, 0, 0.0, 0), fn(a: Weighed, b: Weighed) {
      Weighed(
        a.base +. b.base,
        a.base_solved + b.base_solved,
        a.other +. b.other,
        a.other_solved + b.other_solved,
      )
    })
  let cost = fn(spent, solved) { float.divide(spent, int.to_float(solved)) }
  use base <- result.try(cost(base, base_solved))
  use other <- result.try(cost(other, other_solved))
  float.divide(other, base)
}

fn index(items) {
  list.index_map(items, fn(item, index) { #(index, item) }) |> dict.from_list
}

fn describe(ratio) {
  let show = fn(value) { float.to_string(float.to_precision(value, 2)) }
  case ratio {
    Ok(Ratio(value:, low:, high:)) ->
      show(value) <> " (" <> show(low) <> " to " <> show(high) <> ")"
    Error(Nil) -> "-"
  }
}

/// Where the tokens went: the output of every loop by its verdict.
pub fn waste(rows: List(Row)) -> String {
  let lines =
    list.flat_map(groups(rows), fn(group) {
      let #(#(model, prompt, how), rows) = group
      let loops = list.flat_map(rows, fn(row) { row.loops })
      let verdicts = list.map(loops, fn(loop) { loop.verdict }) |> list.unique
      let total = list.fold(loops, 0, fn(total, loop) { total + loop.output })
      list.map(list.sort(verdicts, string.compare), fn(verdict) {
        let loops = list.filter(loops, fn(loop) { loop.verdict == verdict })
        let spent = list.fold(loops, 0, fn(total, loop) { total + loop.output })
        let part = percent(spent, total)
        let count = int.to_string(list.length(loops))
        [model, prompt, how, verdict, count, part]
      })
    })
  align([["model", "prompt", "how", "program", "loops", "output"], ..lines])
}

/// The tasks that did not always pass, with the verdicts.
pub fn failures(rows: List(Row)) -> String {
  let tasks = list.map(rows, fn(row) { row.task }) |> list.unique
  list.filter_map(tasks, fn(task) {
    let verdicts =
      list.filter(rows, fn(row) { row.task == task && row.verdict != "passed" })
      |> list.map(fn(row) { row.model <> " " <> row.verdict })
    case verdicts {
      [] -> Error(Nil)
      _ -> Ok(task <> ": " <> string.join(verdicts, ", "))
    }
  })
  |> string.join("\n")
}

fn tier(row: Row) {
  string.split(row.task, "/") |> list.first |> result.unwrap("")
}

fn answered(row: Row) {
  row.verdict != "unavailable"
}

fn passed(row: Row) {
  row.verdict == "passed"
}

fn score(rows) {
  let rows = list.filter(rows, answered)
  let solved = list.count(rows, passed)
  case list.length(rows) {
    0 -> "-"
    total ->
      int.to_string(solved)
      <> "/"
      <> int.to_string(total)
      <> " "
      <> percent(solved, total)
  }
}

fn percent(part, of) {
  let of = int.to_float(int.max(of, 1))
  int.to_string(float.round(int.to_float(part * 100) /. of)) <> "%"
}

/// Small numbers need a decimal, there are about 2 loops for each task.
fn shorten(cost) {
  case cost <. 100.0 {
    True -> float.to_string(float.to_precision(cost, 2))
    False -> int.to_string(float.round(cost))
  }
}

fn align(rows: List(List(String))) {
  let widths =
    list.transpose(rows)
    |> list.map(fn(column) {
      list.fold(column, 0, fn(width, cell) {
        int.max(width, string.length(cell))
      })
    })
  list.map(rows, fn(row) {
    list.zip(row, widths)
    |> list.map(fn(pair) { string.pad_end(pair.0, pair.1, " ") })
    |> string.join("  ")
    |> string.trim_end
  })
  |> string.join("\n")
}
