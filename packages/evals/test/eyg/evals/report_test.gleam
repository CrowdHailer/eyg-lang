import eyg/evals/attempt
import eyg/evals/grade
import eyg/evals/report
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import overlay/llm/stream

fn row(model, task, verdict) {
  attempt.Attempt(
    verdict:,
    code: "1",
    first: Some(verdict),
    runs: 1,
    usage: stream.Usage(10, 20),
  )
  |> report.row(model, "a", "one-shot", task, 1, _)
}

pub fn rows_can_be_read_again_test() {
  let rows = [
    row("m", "small/a", grade.Passed),
    row("m", "small/b", grade.Wrong("\"\n\"")),
  ]
  let text = list.map(rows, report.encode) |> string.join("\n")
  assert Ok(rows) == report.read(text <> "\n")
}

pub fn table_has_a_score_for_each_tier_test() {
  let rows = [
    row("big", "small/a", grade.Passed),
    row("big", "large/b", grade.Wrong("1")),
    row("tiny", "small/a", grade.Wrong("1")),
    row("tiny", "large/b", grade.Unavailable("busy")),
  ]
  assert "model  prompt  how       large   small     all      tokens  lost
big    a       one-shot  0/1 0%  1/1 100%  1/2 50%  20      0
tiny   a       one-shot  -       0/1 0%    0/1 0%   20      1" == report.table(
      rows,
    )
  assert "small/a: tiny wrong\nlarge/b: big wrong, tiny unavailable"
    == report.failures(rows)
}

pub fn an_attempt_without_a_program_test() {
  let attempt = attempt.Attempt(grade.NoProgram("hi"), "", None, 0, stream.zero)
  let row = report.row("m", "a", "one-shot", "small/a", 1, attempt)
  assert #("no program", "", "hi") == #(row.verdict, row.first, row.detail)
}
