//// Keep the result of attempts as lines of JSON and compare them.

import eyg/evals/attempt.{type Attempt}
import eyg/evals/grade
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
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
    /// Empty unless the agent ran a program.
    first: String,
    runs: Int,
    input: Int,
    output: Int,
    detail: String,
    code: String,
  )
}

pub fn row(model, prompt, architecture, task, sample, attempt: Attempt) -> Row {
  let attempt.Attempt(verdict:, code:, first:, runs:, usage:) = attempt
  let stream.Usage(input:, output:) = usage
  let first = case first {
    Some(verdict) -> grade.label(verdict)
    None -> ""
  }
  let detail = grade.shorten(grade.detail(verdict), 1500)
  Row(
    model:,
    prompt:,
    architecture:,
    task:,
    sample:,
    verdict: grade.label(verdict),
    first:,
    runs:,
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
    #("first", json.string(row.first)),
    #("runs", json.int(row.runs)),
    #("input", json.int(row.input)),
    #("output", json.int(row.output)),
    #("detail", json.string(row.detail)),
    #("code", json.string(row.code)),
  ])
  |> json.to_string
}

pub fn decoder() {
  use model <- decode.field("model", decode.string)
  use prompt <- decode.field("prompt", decode.string)
  use architecture <- decode.field("architecture", decode.string)
  use task <- decode.field("task", decode.string)
  use sample <- decode.field("sample", decode.int)
  use verdict <- decode.field("verdict", decode.string)
  use first <- decode.field("first", decode.string)
  use runs <- decode.field("runs", decode.int)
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
    first:,
    runs:,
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

/// Passed out of the attempts that had a reply, for every model and prompt.
pub fn table(rows: List(Row)) -> String {
  let tiers = list.map(rows, tier) |> list.unique |> list.sort(string.compare)
  let groups =
    list.map(rows, fn(row) { #(row.model, row.prompt, row.architecture) })
    |> list.unique
  let header =
    list.flatten([["model", "prompt", "how"], tiers, ["all", "tokens", "lost"]])
  let lines =
    list.map(groups, fn(group) {
      let rows =
        list.filter(rows, fn(row) {
          #(row.model, row.prompt, row.architecture) == group
        })
      let scores =
        list.map(tiers, fn(name) {
          score(list.filter(rows, fn(row) { tier(row) == name }))
        })
      let answered = list.filter(rows, answered)
      let output = list.fold(answered, 0, fn(total, row) { total + row.output })
      let average = case list.length(answered) {
        0 -> "-"
        count -> int.to_string(output / count)
      }
      let lost = list.length(rows) - list.length(answered)
      list.flatten([
        [group.0, group.1, group.2],
        scores,
        [score(rows), average, int.to_string(lost)],
      ])
    })
  align([header, ..lines])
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

fn score(rows) {
  let rows = list.filter(rows, answered)
  let passed = list.count(rows, fn(row: Row) { row.verdict == "passed" })
  case list.length(rows) {
    0 -> "-"
    total -> {
      let percent = int.to_float(passed * 100) /. int.to_float(total)
      int.to_string(passed)
      <> "/"
      <> int.to_string(total)
      <> " "
      <> int.to_string(float.round(percent))
      <> "%"
    }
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
