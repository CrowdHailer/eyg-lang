import gleam/dict
import gleam/list
import gleam/option.{Some}
import gleeunit/should
import showcase
import showcase/agency
import showcase/design
import showcase/gate
import showcase/inspect
import showcase/model
import showcase/rewind
import showcase/slip
import showcase/views

fn light() {
  list.index_map(design.all(), fn(d, i) { #(d, i) })
  |> list.filter(fn(entry) { design.is_second(entry.0) })
  |> list.map(fn(entry) { entry.1 })
}

/// Every agent request and every revision is a real program with no type errors.
pub fn programs_check_test() {
  let programs =
    list.append(
      list.map(slip.requests(), fn(r) { r.code }),
      list.map(rewind.revisions(), fn(r) { r.code }),
    )
  list.each(programs, fn(code) {
    let assert Ok(report) = inspect.inspect(code)
    report.problems |> should.equal([])
    list.each(report.effects, fn(e) { e.known |> should.be_true })
  })
}

pub fn diff_test() {
  rewind.diff("a\nb\nc", "a\nx\nc")
  |> should.equal([
    rewind.Same("a"),
    rewind.Removed("b"),
    rewind.Added("x"),
    rewind.Same("c"),
  ])
  rewind.diff("", "a") |> should.equal([rewind.Removed(""), rewind.Added("a")])
}

pub fn policy_code_test() {
  let m = model.init(10, model.Home)
  agency.snake("ReadFile") |> should.equal("read_file")
  agency.snake("Env") |> should.equal("env")
  let source = agency.policy_code(m, ["ReadFile", "WriteFile", "Env"])
  source
  |> should.equal(
    "{
  read_file: (value) -> { Pass(value) },
  write_file: (_) -> { Mock(Ok({})) },
  env: (_) -> { Mock(None({})) },
  ..policy.deny_all
}",
  )
  // It is EYG, the only problem is that `policy` is not in scope here.
  let assert Ok(report) = inspect.inspect(source)
  list.length(report.problems) |> should.equal(1)
}

pub fn binaries_show_their_size_test() {
  gate.line(gate.reply("ReadFile", gate.empty(), model.Pass, 0))
  |> should.equal("Ok(<24 bytes>)")
}

pub fn decisions_are_recorded_test() {
  let m = model.init(11, model.Approvals)
  let m = showcase.act(m, model.Decide(0, model.Refused))
  dict.get(m.decisions, 0) |> should.equal(Ok(model.Refused))
}

/// Every page of a light design draws, signed in or out, with each example program.
pub fn every_light_page_draws_test() {
  list.each(light(), fn(i) {
    list.each(model.pages_for(i), fn(page) {
      list.each(model.example_programs, fn(example) {
        let m = model.Model(..model.init(i, page), program: example.1)
        views.render(m)
        views.render(
          model.Model(..m, user: Some(#("ada@example.com", "ada")), tried: True),
        )
        Nil
      })
    })
  })
}
