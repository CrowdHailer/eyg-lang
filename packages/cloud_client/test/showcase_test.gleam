import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleeunit/should
import showcase
import showcase/canvas
import showcase/design
import showcase/model.{type Model, Model}
import showcase/views

pub fn parse_hash_test() {
  showcase.parse_hash("3-boxes") |> should.equal(#(2, model.Boxes))
  showcase.parse_hash("3/boxes") |> should.equal(#(2, model.Boxes))
  showcase.parse_hash("10-terminal") |> should.equal(#(9, model.Terminal))
  showcase.parse_hash("7") |> should.equal(#(6, model.Home))
  showcase.parse_hash("16/docs") |> should.equal(#(0, model.Docs))
  showcase.parse_hash("11-inspect") |> should.equal(#(10, model.Inspect))
  // A page the design does not have shows its home.
  showcase.parse_hash("11-pricing") |> should.equal(#(10, model.Home))
  showcase.parse_hash("") |> should.equal(#(0, model.Home))
}

pub fn hash_round_trip_test() {
  list.each(model.pages, fn(page) {
    let m = model.init(4, page)
    showcase.parse_hash(showcase.hash(m)) |> should.equal(#(4, page))
  })
}

fn filled(mode) {
  Model(
    ..model.init(0, model.Home),
    mode:,
    email: "ada@example.com",
    password: "analytical",
  )
}

pub fn sign_in_test() {
  let m = showcase.act(filled(model.SignIn), model.SubmitAuth)
  m.user |> should.equal(Some(#("ada@example.com", "example")))
  m.page |> should.equal(model.Boxes)
  m.password |> should.equal("")
}

pub fn sign_up_needs_organisation_test() {
  let m = showcase.act(filled(model.SignUp), model.SubmitAuth)
  m.user |> should.equal(None)
  should.be_true(option.is_some(m.problem))
  let m =
    showcase.act(
      Model(..filled(model.SignUp), organisation: "engines"),
      model.SubmitAuth,
    )
  m.user |> should.equal(Some(#("ada@example.com", "engines")))
}

pub fn short_password_test() {
  let m =
    showcase.act(
      Model(..filled(model.SignIn), password: "short"),
      model.SubmitAuth,
    )
  m.user |> should.equal(None)
  should.be_true(option.is_some(m.problem))
}

fn run(m: Model, code) {
  showcase.act(Model(..m, draft: code), model.Run)
}

pub fn terminal_keeps_variables_test() {
  let m =
    model.init(0, model.Terminal)
    |> run("let answer = !int_multiply(6, 7)")
    |> run("!int_add(answer, 1)")
  case m.transcript {
    [model.Line(_, "42", True), model.Line(_, "43", True)] -> Nil
    _ -> panic as "expected 42 then 43"
  }
}

pub fn terminal_reports_errors_test() {
  let m = model.init(0, model.Terminal) |> run("!int_add(missing, 1)")
  case m.transcript {
    [model.Line(_, _, False)] -> Nil
    _ -> panic as "expected a failed line"
  }
}

pub fn every_view_renders_test() {
  list.each(canvas.count(design.count()), fn(i) {
    list.each(model.pages_for(i), fn(page) {
      let frame = views.render(model.init(i, page))
      should.be_true(frame.hot != [])
    })
  })
}

pub fn auth_opens_overlay_for_hidden_forms_test() {
  list.each(canvas.count(design.count()), fn(i) {
    let assert Ok(inner) = list.last(model.pages_for(i))
    let m = showcase.act(model.init(i, inner), model.Auth(model.SignUp))
    m.focus |> should.equal(Some(model.Email))
    case design.get(i).login {
      design.Modal | design.Drawer | design.CommandBar | design.Dropdown -> {
        m.open |> should.be_true
        m.page |> should.equal(inner)
      }
      _ -> m.page |> should.equal(model.Home)
    }
    // Every design's open form can be drawn.
    views.render(m)
  })
}

pub fn catalogue_lists_every_design_test() {
  let assert Ok(names) =
    json.parse(
      showcase.catalogue(),
      decode.list(decode.at(["name"], decode.string)),
    )
  list.length(names) |> should.equal(design.count())
}
