import eyg/evals/attempt
import eyg/evals/grade
import eyg/evals/report
import gleam/int
import gleam/list
import gleam/string
import overlay/llm/stream

fn row(model, prompt, task, verdicts) {
  let loops =
    list.map(verdicts, fn(verdict) {
      attempt.Loop(verdict, stream.Usage(100, 20))
    })
  let verdict = case list.last(verdicts) {
    Ok(verdict) -> verdict
    Error(Nil) -> grade.Unavailable("busy")
  }
  let count = list.length(loops)
  let usage = stream.Usage(100 * count, 20 * count)
  attempt.Attempt(verdict:, code: "1", loops:, usage:)
  |> report.row(model, prompt, "agentic", task, 1, _)
}

const wrong = grade.Wrong("\"\n\"")

pub fn rows_can_be_read_again_test() {
  let rows = [
    row("m", "a", "small/a", [wrong, grade.Passed]),
    row("m", "a", "small/b", [wrong]),
  ]
  let text = list.map(rows, report.encode) |> string.join("\n")
  assert Ok(rows) == report.read(text <> "\n")
}

pub fn table_has_the_cost_of_a_solved_task_test() {
  let rows = [
    row("big", "a", "small/a", [grade.Passed]),
    row("big", "a", "small/c", [wrong, grade.Passed]),
    // The cost of failures is paid by the tasks that were solved.
    row("big", "a", "large/b", [wrong, wrong]),
    row("tiny", "a", "small/a", [wrong]),
    row("tiny", "a", "large/b", []),
  ]
  assert "model  prompt  how      large   small     all      loops  output  tokens  lost
big    a       agentic  0/1 0%  2/2 100%  2/3 67%  2.5    50.0    300     0
tiny   a       agentic  -       0/1 0%    0/1 0%   -      -       -       1"
    == report.table(rows)
  assert "small/a: tiny wrong\nlarge/b: big wrong, tiny unavailable"
    == report.failures(rows)
}

pub fn a_reply_without_a_program_is_a_loop_test() {
  let attempt =
    attempt.Attempt(grade.NoProgram("hi"), "", [], stream.Usage(5, 5))
  let missing = report.row("m", "a", "agentic", "small/a", 1, attempt)
  assert #("no program", "hi") == #(missing.verdict, missing.detail)
  let assert [_, line] =
    report.table([missing, row("m", "a", "small/b", [grade.Passed])])
    |> string.split("\n")
  assert string.contains(line, "1/2 50%  2.0 ")
}

fn tasks(count) {
  list.repeat("small/", count)
  |> list.index_map(fn(tier, n) { tier <> int.to_string(n) })
}

pub fn prompts_are_compared_on_the_same_tasks_test() {
  let slow =
    list.map(tasks(20), row("m", "slow", _, [wrong, wrong, grade.Passed]))
  let fast = list.map(tasks(20), row("m", "fast", _, [grade.Passed]))
  // Has no pair so makes no difference.
  let other = row("m", "fast", "large/z", [wrong, wrong, wrong, wrong])
  let assert [_, line] =
    report.comparison(list.flatten([slow, fast, [other]]))
    |> string.split("\n")
  assert string.contains(line, "fast / slow  agentic  20 ")
  assert string.contains(line, "0.33 (0.33 to 0.33)")
  assert "" == report.comparison(slow)
}

pub fn a_few_mixed_results_are_not_evidence_test() {
  let passes = fn(row: report.Row) { #([row], [row]) }
  let a = row("m", "a", "small/1", [grade.Passed])
  let b = row("m", "b", "small/1", [wrong, grade.Passed])
  let pairs = [#([a], [b]), #([b], [a]), #([a], [b]), passes(a), #([b], [a])]
  let assert Ok(report.Ratio(value: _, low:, high:)) =
    report.ratio(pairs, fn(row) { list.length(row.loops) })
  assert low <. 1.0 && high >. 1.0
  let never = [#([a], [row("m", "b", "small/1", [wrong])])]
  assert Error(Nil) == report.ratio(never, fn(row) { row.output })
}

pub fn waste_is_grouped_by_verdict_test() {
  let rows = [
    row("m", "a", "small/a", [wrong, wrong, wrong, grade.Passed]),
  ]
  assert "model  prompt  how      program  loops  output
m      a       agentic  passed   1      25%
m      a       agentic  wrong    3      75%" == report.waste(rows)
}
