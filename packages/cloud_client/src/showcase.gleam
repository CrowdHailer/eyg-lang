//// Ten designs for the home page and views of EYG cloud, each a terminal interface in the browser.
////
//// The screen is always 240 cells wide and 64 tall, drawn into an etui buffer and shown by `cloud_client/screen`.
//// The hash of the page is `<design>-<page>`, such as `#3-boxes`, so a design and page can be linked to.
//// Signing in and up is checked in the page and nothing is sent anywhere, it is a design to try.

import cloud_client/screen
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/parser
import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import lustre
import lustre/attribute
import lustre/effect.{type Effect}
import lustre/element/html
import lustre/event
import showcase/agency
import showcase/canvas
import showcase/collage
import showcase/design
import showcase/model.{type Action, type Model, Model}
import showcase/series
import showcase/ui
import showcase/views

pub fn main() {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}

pub type Message {
  Key(String)
  Click(Float, Float)
  Hash(String)
}

@external(javascript, "./showcase_ffi.mjs", "watch_size")
fn watch_size() -> Nil

@external(javascript, "./showcase_ffi.mjs", "watch_keys")
fn watch_keys() -> Nil

@external(javascript, "./showcase_ffi.mjs", "cell_at")
fn cell_at(x: Float, y: Float) -> #(Int, Int)

@external(javascript, "./showcase_ffi.mjs", "read_hash")
fn read_hash() -> String

@external(javascript, "./showcase_ffi.mjs", "write_hash")
fn write_hash(hash: String) -> Nil

@external(javascript, "./showcase_ffi.mjs", "on_hash")
fn on_hash(changed: fn(String) -> Nil) -> Nil

@external(javascript, "./showcase_ffi.mjs", "focus")
fn focus() -> Nil

fn init(_) -> #(Model, Effect(Message)) {
  let #(index, page) = parse_hash(read_hash())
  let start =
    effect.from(fn(dispatch) {
      watch_size()
      watch_keys()
      on_hash(fn(hash) { dispatch(Hash(hash)) })
      focus()
    })
  let model =
    list.fold(seeds, model.init(index, page), fn(model, code) {
      run(Model(..model, draft: code))
    })
  #(Model(..model, focus: arrival_focus(page)), start)
}

/// The terminal takes the keyboard as soon as it is shown.
fn arrival_focus(page: model.Page) -> option.Option(model.Focus) {
  case page {
    model.Terminal -> Some(model.Draft)
    _ -> None
  }
}

/// Lines already run in the terminal when the page opens, run for real.
const seeds = [
  "let greeting = \"hello, cloud\"",
  "!string_append(greeting, \"!\")",
  "let answer = !int_multiply(6, 7)",
  "{box: \"home\", revision: 42, answer: answer}",
  "!int_add(missing, 1)",
]

/// `3-boxes` is the third design's boxes page, designs count from 1.
/// `3/boxes` is read the same way.
pub fn parse_hash(hash: String) -> #(Int, model.Page) {
  let #(number, slug) = case string.split_once(hash, "-") {
    Ok(#(number, slug)) -> #(number, slug)
    Error(Nil) ->
      case string.split_once(hash, "/") {
        Ok(#(number, slug)) -> #(number, slug)
        Error(Nil) -> #(hash, "home")
      }
  }
  let index = case int.parse(number) {
    Ok(n) if n >= 1 && n <= 15 -> n - 1
    _ -> 0
  }
  let page =
    list.find(model.every_page, fn(p) { model.page_slug(p) == slug })
    |> option.from_result
    |> option.unwrap(model.Home)
  let page = case list.contains(model.pages_for(index), page) {
    True -> page
    False -> model.Home
  }
  #(index, page)
}

pub fn hash(model: Model) -> String {
  int.to_string(model.design + 1) <> "-" <> model.page_slug(model.page)
}

fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  let next = case message {
    Key(key) -> key_pressed(model, key)
    Click(x, y) -> {
      let #(col, row) = cell_at(x, y)
      case ui.hit(views.render(model), col, row) {
        Some(action) -> act(model, action)
        // A click on nothing leaves the form or terminal.
        None -> Model(..model, focus: None)
      }
    }
    Hash(hash) -> {
      let #(index, page) = parse_hash(hash)
      case index == model.design && page == model.page {
        True -> model
        False ->
          Model(
            ..model,
            design: index,
            page:,
            open: False,
            focus: arrival_focus(page),
          )
      }
    }
  }
  let remember = effect.from(fn(_) { write_hash(hash(next)) })
  #(next, remember)
}

/// Do what a click or key asks.
pub fn act(model: Model, action: Action) -> Model {
  let d = design.get(model.design)
  case action {
    model.Go(page) ->
      Model(
        ..model,
        page:,
        open: False,
        selected: 0,
        problem: None,
        focus: arrival_focus(page),
      )
    model.Auth(mode) ->
      case model.user {
        Some(_) -> Model(..model, page: model.Home, open: False, focus: None)
        None -> {
          let behind_button = case d.login {
            design.Modal
            | design.Drawer
            | design.CommandBar
            | design.Dropdown -> True
            _ -> False
          }
          Model(
            ..model,
            mode:,
            problem: None,
            open: behind_button,
            page: case behind_button {
              True -> model.page
              False -> model.Home
            },
            focus: Some(model.Email),
          )
        }
      }
    model.CloseAuth -> Model(..model, open: False, focus: None, problem: None)
    model.Focus(f) -> Model(..model, focus: Some(f))
    model.SubmitAuth -> submit(model)
    model.SignOut ->
      Model(..model, user: None, page: model.Home, focus: None, open: False)
    model.Select(i) -> Model(..model, selected: i)
    model.Yearly(yearly) -> Model(..model, yearly:)
    model.Design(index) -> {
      let page = case list.contains(model.pages_for(index), model.page) {
        True -> model.page
        False -> model.Home
      }
      Model(..model, design: index, page:, open: False, focus: None)
    }
    model.Run -> run(model)
    model.SetRule(label, rule) ->
      Model(..model, rules: dict.insert(model.rules, label, rule))
    model.CycleRule(label) ->
      Model(
        ..model,
        rules: dict.insert(
          model.rules,
          label,
          model.next_rule(label, model.rule_of(model, label)),
        ),
      )
    model.Decide(i, decision) ->
      Model(..model, decisions: dict.insert(model.decisions, i, decision))
    model.Example(i) ->
      case list.drop(model.example_programs, i) {
        [#(_, code), ..] ->
          Model(..model, program: code, tried: False, focus: None)
        [] -> model
      }
    model.Try -> Model(..model, tried: True, focus: None)
  }
}

/// Check the form as the service would, then sign in. Nothing leaves the page.
fn submit(model: Model) -> Model {
  let email = string.trim(model.email)
  let problem = case
    string.contains(email, "@") && string.contains(email, "."),
    string.length(model.password) >= 8,
    model.mode,
    string.trim(model.organisation)
  {
    False, _, _, _ -> Some("Enter an email address, like you@example.com")
    _, False, _, _ -> Some("Passwords are at least 8 characters")
    _, _, model.SignUp, "" ->
      Some("Name your organisation, it holds your boxes")
    _, _, _, _ -> None
  }
  case problem {
    Some(_) -> Model(..model, problem:)
    None -> {
      let organisation = case model.mode, string.split_once(email, "@") {
        model.SignUp, _ -> string.trim(model.organisation)
        _, Ok(#(_, domain)) ->
          string.split_once(domain, ".")
          |> option.from_result
          |> option.map(fn(parts) { parts.0 })
          |> option.unwrap(domain)
        _, _ -> "personal"
      }
      Model(
        ..model,
        user: Some(#(email, organisation)),
        password: "",
        problem: None,
        open: False,
        focus: None,
        page: model.Boxes,
        selected: 0,
      )
    }
  }
}

fn key_pressed(model: Model, key: String) -> Model {
  case model.focus {
    Some(model.Email) | Some(model.Password) | Some(model.Organisation) ->
      form_key(model, key)
    Some(model.Submit) | Some(model.Switch) -> form_key(model, key)
    Some(model.Draft) -> draft_key(model, key)
    Some(model.Program) -> program_key(model, key)
    None ->
      case series.key(design.get(model.design).login, model, key) {
        Some(action) -> act(model, action)
        None -> nav_key(model, key)
      }
  }
}

fn form_key(model: Model, key: String) -> Model {
  let order = model.form_order(model.mode)
  let move = fn(step) {
    let index =
      list.index_fold(order, 0, fn(acc, f, i) {
        case Some(f) == model.focus {
          True -> i
          False -> acc
        }
      })
    let n = list.length(order)
    let next = { index + step + n } % n
    Model(
      ..model,
      focus: list.drop(order, next) |> list.first |> option.from_result,
    )
  }
  case key, model.focus {
    "tab", _ | "down", _ -> move(1)
    "shift+tab", _ | "up", _ -> move(-1)
    "esc", _ -> act(model, model.CloseAuth)
    "enter", Some(model.Submit) -> submit(model)
    "enter", Some(model.Switch) ->
      act(
        model,
        model.Auth(case model.mode {
          model.SignIn -> model.SignUp
          model.SignUp -> model.SignIn
        }),
      )
    "enter", Some(model.Organisation) -> submit(model)
    "enter", Some(model.Password) ->
      case model.mode {
        model.SignIn -> submit(model)
        model.SignUp -> move(1)
      }
    "enter", _ -> move(1)
    "backspace", Some(f) -> edit(model, f, fn(s) { string.drop_end(s, 1) })
    _, Some(f) ->
      case string.length(key) {
        1 -> edit(model, f, fn(s) { s <> key })
        _ -> model
      }
    _, None -> model
  }
}

fn edit(model: Model, f: model.Focus, change: fn(String) -> String) -> Model {
  case f {
    model.Email -> Model(..model, email: change(model.email), problem: None)
    model.Password ->
      Model(..model, password: change(model.password), problem: None)
    model.Organisation ->
      Model(..model, organisation: change(model.organisation), problem: None)
    model.Draft -> Model(..model, draft: change(model.draft))
    _ -> model
  }
}

fn draft_key(model: Model, key: String) -> Model {
  case key {
    "enter" -> run(model)
    "esc" -> Model(..model, focus: None)
    "backspace" -> edit(model, model.Draft, fn(s) { string.drop_end(s, 1) })
    "up" ->
      case list.last(model.transcript) {
        Ok(line) -> Model(..model, draft: line.code)
        Error(Nil) -> model
      }
    "ctrl+l" -> Model(..model, transcript: [])
    _ ->
      case string.length(key) {
        1 -> edit(model, model.Draft, fn(s) { s <> key })
        _ -> model
      }
  }
}

/// Editing the program on the inspect page.
fn program_key(model: Model, key: String) -> Model {
  let change = fn(f) { Model(..model, program: f(model.program), tried: False) }
  case key {
    "esc" -> Model(..model, focus: None)
    "enter" -> change(fn(s) { s <> "\n" })
    "tab" -> change(fn(s) { s <> "  " })
    "backspace" -> change(fn(s) { string.drop_end(s, 1) })
    _ ->
      case string.length(key) {
        1 -> change(fn(s) { s <> key })
        _ -> model
      }
  }
}

fn nav_key(model: Model, key: String) -> Model {
  let count = design.count()
  let page =
    list.find(model.pages_for(model.design), fn(p) { model.page_key(p) == key })
  case key, page {
    _, Ok(page) -> act(model, model.Go(page))
    _, _ -> other_key(model, key, count)
  }
}

fn other_key(model: Model, key: String, count: Int) -> Model {
  case key {
    "l" -> act(model, model.Auth(model.SignIn))
    "u" -> act(model, model.Auth(model.SignUp))
    "o" -> act(model, model.SignOut)
    "tab" -> act(model, model.Auth(model.mode))
    "y" -> Model(..model, yearly: !model.yearly)
    "j" | "down" -> Model(..model, selected: model.selected + 1)
    "k" | "up" -> Model(..model, selected: int.max(0, model.selected - 1))
    "]" -> act(model, model.Design({ model.design + 1 } % count))
    "[" -> act(model, model.Design({ model.design + count - 1 } % count))
    "esc" -> act(model, model.CloseAuth)
    "enter" ->
      case model.page {
        model.Boxes -> act(model, model.Go(model.Terminal))
        model.Terminal -> act(model, model.Focus(model.Draft))
        _ -> model
      }
    _ -> model
  }
}

// --- Running EYG ------------------------------------------------------------

/// Run the draft with the variables of earlier lines, `let x = 1` keeps `x` for later lines.
fn run(model: Model) -> Model {
  let code = string.trim(model.draft)
  case code {
    "" -> model
    _ -> {
      let earlier =
        list.filter_map(model.transcript, fn(line) {
          case line.ok, string.starts_with(line.code, "let ") {
            True, True -> Ok(line.code)
            _, _ -> Error(Nil)
          }
        })
      let program = case string.split_once(code, "=") {
        Ok(#("let " <> name, _)) -> code <> "\n" <> string.trim(name)
        _ -> code
      }
      let source = string.join(list.append(earlier, [program]), "\n")
      let line = case parser.all_from_string(source) {
        Error(reason) -> {
          let message =
            parser.format_error(reason, source)
            |> string.split("\n")
            |> list.first
            |> option.from_result
            |> option.unwrap("could not parse")
          model.Line(code, message, False)
        }
        Ok(tree) ->
          case expression.execute(tree, []) {
            Ok(value) -> model.Line(code, simple_debug.inspect(value), True)
            Error(#(reason, _, _, _)) ->
              model.Line(code, simple_debug.describe(reason), False)
          }
      }
      Model(
        ..model,
        draft: "",
        transcript: list.append(model.transcript, [line]),
      )
    }
  }
}

// --- View -------------------------------------------------------------------

fn view(model: Model) {
  let d = design.get(model.design)
  let frame = views.render(model)
  let position =
    decode.one_of(decode.float, [decode.int |> decode.map(int.to_float)])
  html.pre(
    [
      attribute.class("showcase"),
      attribute.tabindex(0),
      attribute.autofocus(True),
      attribute.attribute("aria-label", "EYG cloud, " <> d.name),
      attribute.style("color", canvas.to_hex(d.ink)),
      attribute.style("background", canvas.to_hex(d.page)),
      event.on("keydown", screen.key(Key)),
      event.on("click", {
        use x <- decode.field("clientX", position)
        use y <- decode.field("clientY", position)
        decode.success(Click(x, y))
      }),
    ],
    screen.spans(frame.buffer, canvas.to_hex(d.ink), canvas.to_hex(d.page)),
  )
}

// --- Catalogue --------------------------------------------------------------

/// The designs as JSON, for a page that shows their guidelines and palettes beside the screen.
pub fn catalogue() -> String {
  json.array(list.index_map(design.all(), fn(d, i) { #(d, i) }), fn(entry) {
    let #(d, index) = entry
    let palette = [
      #("page", d.page),
      #("ink", d.ink),
      #("muted", d.muted),
      #("line", d.line),
      #("panel", d.panel),
      #("field", d.field),
      #("accent", d.accent),
      #("accent 2", d.accent2),
    ]
    json.object([
      #("name", json.string(d.name)),
      #("mood", json.string(d.mood)),
      #("guidelines", json.array(d.guidelines, json.string)),
      #("login", json.string(login_name(d.login))),
      #(
        "series",
        json.int(case design.is_second(d) {
          True -> 2
          False -> 1
        }),
      ),
      #(
        "pages",
        json.array(model.pages_for(index), fn(p) {
          json.preprocessed_array([
            json.string(model.page_slug(p)),
            json.string(model.page_name(p)),
            json.string(model.page_key(p)),
          ])
        }),
      ),
      #("dark", json.bool(design.is_dark(d))),
      #(
        "rules",
        json.array(
          case design.is_second(d) {
            True -> {
              let t = agency.tones(d)
              [#("pass", t.pass), #("mock", t.mock), #("deny", t.deny)]
              |> list.append(
                list.index_map(t.bright, fn(c, i) {
                  #("bright " <> int.to_string(i + 1), c)
                }),
              )
            }
            False -> []
          },
          fn(entry) {
            json.object([
              #("name", json.string(entry.0)),
              #("hex", json.string(canvas.to_hex(entry.1))),
            ])
          },
        ),
      ),
      #(
        "palette",
        json.array(palette, fn(entry) {
          json.object([
            #("name", json.string(entry.0)),
            #("hex", json.string(canvas.to_hex(entry.1))),
          ])
        }),
      ),
      #(
        "wall",
        json.array(collage.swatches, fn(swatch) {
          json.object([
            #("name", json.string(swatch.name)),
            #("from", json.string(swatch.hex)),
            #(
              "hex",
              json.string(canvas.to_hex(d.grade(canvas.hex(swatch.hex)))),
            ),
          ])
        }),
      ),
    ])
  })
  |> json.to_string
}

fn login_name(login: design.Login) -> String {
  case login {
    design.Centered -> "Card in the centre of the wall"
    design.TopLeft -> "Card in the top left corner"
    design.TopRight -> "Card in the top right corner"
    design.BottomLeft -> "Card in the bottom left corner"
    design.BottomRight -> "Card in the bottom right corner"
    design.Modal -> "Button that opens a dialog"
    design.Drawer -> "Button that slides in a drawer"
    design.Inline -> "Form already shown beside the headline"
    design.InTile -> "Form inside a tile of the wall"
    design.CommandBar -> "Key that turns the command bar into a prompt"
    design.Clipboard -> "On the clipboard Penelopea holds"
    design.Signature -> "The signature line of a permission slip"
    design.Dropdown -> "Button that drops a panel from the top bar"
    design.Aside -> "A column on the right, always shown"
    design.Handle -> "Claim a handle, in a bar under the headline"
  }
}
