//// The pages of the showcase, drawn for a design.

import gleam/float
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import showcase/canvas.{View}
import showcase/collage
import showcase/design.{type Design}
import showcase/model.{type Model, type Page}
import showcase/ui.{type Frame, Primary, Quiet, Secondary, ink, on}

/// The area pages draw in, between the navigation and the hints.
pub type Area {
  Area(x: Int, y: Int, w: Int, h: Int)
}

pub fn render(model: Model) -> Frame {
  let d = design.get(model.design)
  let frame = ui.new(d)
  let #(frame, area) = chrome(frame, model)
  let frame = case model.page {
    model.Home -> home(frame, area, model)
    model.Boxes -> boxes(frame, area, model)
    model.Terminal -> terminal(frame, area, model)
    model.Pricing -> pricing(frame, area, model)
    model.Docs -> docs(frame, area, model)
  }
  overlay(frame, model)
}

// --- Shared pieces ----------------------------------------------------------

fn wall(d: Design, with_mark: Bool) {
  collage.scene(
    grade: d.grade,
    mark_color: case design.is_dark(d) {
      True -> d.ink
      False -> canvas.hex("#ffffff")
    },
    ground_color: canvas.mix(d.page, d.ink, 0.35),
    with_mark:,
  )
}

/// The whole wall fitted into a rectangle.
fn wall_in(frame: Frame, x, y, w, h) -> Frame {
  let d = frame.design
  ui.picture(
    frame,
    x,
    y,
    w,
    h,
    wall(d, True),
    canvas.contain(collage.whole, w, h),
  )
}

/// The wall without the name, where something else hangs in its place.
fn wall_unmarked(frame: Frame, x, y, w, h) -> Frame {
  let d = frame.design
  ui.picture(
    frame,
    x,
    y,
    w,
    h,
    wall(d, False),
    canvas.contain(collage.whole, w, h),
  )
}

/// Part of the wall covering a rectangle.
fn crop(frame: Frame, x, y, w, h, view: canvas.View, ax, ay) -> Frame {
  let d = frame.design
  ui.picture(
    frame,
    x,
    y,
    w,
    h,
    wall(d, False),
    canvas.cover(view, w, h, ax, ay),
  )
}

fn headline(frame: Frame, x, y, size: Int) -> #(Frame, Int) {
  let d = frame.design
  let rows = ui.letters_height(size) + 1
  let frame =
    list.index_fold(d.headline, frame, fn(frame, line, i) {
      ui.letters(frame, x, y + i * rows, line, size, d.headline_fill).0
    })
  #(frame, list.length(d.headline) * rows)
}

fn headline_width(d: Design, size: Int) -> Int {
  list.fold(d.headline, 0, fn(w, line) {
    int.max(w, canvas.text_width(line) * size)
  })
}

fn centred_headline(frame: Frame, x, w, y, size) -> #(Frame, Int) {
  let d = frame.design
  headline(frame, x + { w - headline_width(d, size) } / 2, y, size)
}

const features = [
  #(
    "Boxes",
    "Versioned file systems. Every change is a new root, clone any revision.",
  ),
  #(
    "Terminals",
    "Run EYG with variables that survive restarts, deploys and crashes.",
  ),
  #(
    "Schedules",
    "Wake code on a timetable. Every run is journaled and replayable.",
  ),
  #(
    "Chats",
    "Talk to an llm about a box, its tool calls run in terminals you can read.",
  ),
]

/// A tile of the wall for each feature, so features carry the wall's colours.
fn feature_fill(d: Design, i: Int) -> canvas.Fill {
  let stops = case i % 4 {
    0 -> ["#3b2de8", "#c774f2"]
    1 -> ["#ee3f7e", "#f7a733"]
    2 -> ["#1c9c9a", "#e9f53c"]
    _ -> ["#2be7f2", "#3d2fb0"]
  }
  canvas.grade_fill(canvas.linear(list.map(stops, canvas.hex), 90.0), d.grade)
}

/// The features as a list, each with a small tile, returning the rows used.
fn feature_list(frame: Frame, x, y, w) -> #(Frame, Int) {
  let d = frame.design
  list.index_fold(features, #(frame, 0), fn(acc, feature, i) {
    let #(frame, used) = acc
    let frame =
      ui.swatch(frame, x, y + used, 4, 2, feature_fill(d, i), canvas.straight)
    let frame =
      ui.text(frame, x + 6, y + used, feature.0, ink(d.ink) |> ui.bold)
    let #(frame, rows) =
      ui.paragraph(frame, x + 6, y + used + 1, w - 6, feature.1, ink(d.muted))
    #(frame, used + 1 + rows + 1)
  })
}

/// The features as a row of columns.
fn feature_columns(frame: Frame, x, y, w, count) -> Frame {
  let d = frame.design
  let column = w / count
  list.index_fold(list.take(features, count), frame, fn(frame, feature, i) {
    let cx = x + i * column
    let frame =
      ui.swatch(
        frame,
        cx,
        y,
        column - 4,
        2,
        feature_fill(d, i),
        canvas.straight,
      )
    let frame = ui.text(frame, cx, y + 3, feature.0, ink(d.ink) |> ui.bold)
    ui.paragraph(frame, cx, y + 4, column - 4, feature.1, ink(d.muted)).0
  })
}

// --- Chrome -----------------------------------------------------------------

fn chrome(frame: Frame, model: Model) -> #(Frame, Area) {
  let d = frame.design
  case d.nav {
    design.TopBar -> {
      let frame = top_bar(frame, model)
      #(hints(frame, model, 63), Area(0, 3, 240, 60))
    }
    design.LeftRail -> {
      let frame = left_rail(frame, model)
      #(hints(frame, model, 63), Area(24, 0, 216, 63))
    }
    design.BottomBar -> {
      let frame = status_line(frame, model)
      #(hints(frame, model, 63), Area(0, 0, 240, 62))
    }
  }
}

fn logo(frame: Frame, x, y) -> Frame {
  let d = frame.design
  frame
  |> ui.swatch(x, y, 2, 1, feature_fill(d, 1), canvas.straight)
  |> ui.text(x + 3, y, "EYG", ink(d.ink) |> ui.bold)
  |> ui.text(x + 7, y, "cloud", ink(d.muted))
  |> ui.hot(x, y, 12, 1, model.Go(model.Home))
}

fn nav_link(frame: Frame, x, y, page: Page, current: Page) -> #(Frame, Int) {
  let d = frame.design
  let label = model.page_name(page)
  let ink = case page == current {
    True -> ink(d.accent) |> ui.bold |> ui.underlined
    False -> ink(d.ink)
  }
  let frame =
    frame
    |> ui.text(x, y, label, ink)
    |> ui.hot(x, y, ui.len(label), 1, model.Go(page))
  #(frame, ui.len(label))
}

/// The buttons that start signing in or up, or the account when signed in.
fn account(frame: Frame, right: Int, y: Int, model: Model) -> Frame {
  let d = frame.design
  case model.user {
    Some(#(email, _)) -> {
      let label = "● " <> email
      let w = ui.button_width("Sign out")
      let frame =
        ui.button(
          frame,
          right - w,
          y,
          "Sign out",
          Secondary,
          False,
          model.SignOut,
        ).0
      ui.text(frame, right - w - ui.len(label) - 2, y, label, ink(d.accent))
    }
    None -> {
      let w2 = ui.button_width("Get started")
      let frame =
        ui.button(
          frame,
          right - w2,
          y,
          "Get started",
          Primary,
          False,
          model.Auth(model.SignUp),
        ).0
      let w1 = ui.button_width("Sign in")
      ui.button(
        frame,
        right - w2 - w1 - 1,
        y,
        "Sign in",
        Quiet,
        False,
        model.Auth(model.SignIn),
      ).0
    }
  }
}

fn top_bar(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  let frame = logo(frame, 3, 1)
  let frame =
    list.fold(model.pages, #(frame, 22), fn(acc, page) {
      let #(frame, x) = acc
      let #(frame, w) = nav_link(frame, x, 1, page, model.page)
      #(frame, x + w + 4)
    }).0
  frame
  |> account(237, 1, model)
  |> ui.rule(0, 2, 240, d.line)
}

fn left_rail(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  let rail = canvas.mix(d.page, d.panel, 0.7)
  let frame =
    frame
    |> ui.fill(0, 0, 23, 63, rail)
    |> ui.text(23, 0, "", ink(d.line))
  let frame =
    canvas.count(63)
    |> list.fold(frame, fn(frame, y) { ui.text(frame, 23, y, "│", ink(d.line)) })
  let frame = logo(frame, 2, 1)
  let frame =
    list.index_fold(model.pages, frame, fn(frame, page, i) {
      let y = 5 + i * 2
      let current = page == model.page
      let frame = case current {
        True -> ui.text(frame, 1, y, "▌", ink(d.accent))
        False -> frame
      }
      let frame =
        ui.text(frame, 3, y, model.page_key(page), ink(d.muted))
        |> ui.text(5, y, model.page_name(page), case current {
          True -> ink(d.accent) |> ui.bold
          False -> ink(d.ink)
        })
      ui.hot(frame, 0, y, 23, 1, model.Go(page))
    })
  case model.user {
    Some(#(email, organisation)) ->
      frame
      |> ui.text(2, 54, "signed in", ink(d.muted))
      |> ui.text(2, 55, ellipsis(email, 20), ink(d.accent) |> ui.bold)
      |> ui.text(2, 56, ellipsis(organisation, 20), ink(d.muted))
      |> fn(frame) {
        ui.button(frame, 2, 58, "Sign out", Secondary, False, model.SignOut).0
      }
    None ->
      frame
      |> fn(frame) {
        ui.button(
          frame,
          2,
          56,
          "Sign in",
          Secondary,
          False,
          model.Auth(model.SignIn),
        ).0
      }
      |> fn(frame) {
        ui.button(
          frame,
          2,
          58,
          "Get started",
          Primary,
          False,
          model.Auth(model.SignUp),
        ).0
      }
  }
}

fn status_line(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  let bar = d.panel
  let frame = ui.fill(frame, 0, 62, 240, 1, bar)
  let mode = case model.open, model.page {
    True, _ -> " SIGN " <> mode_word(model.mode) <> " "
    _, model.Terminal -> " INSERT "
    _, _ -> " NORMAL "
  }
  let frame =
    ui.text(frame, 0, 62, mode, ink(d.on_accent) |> on(d.accent) |> ui.bold)
  let frame =
    list.fold(model.pages, #(frame, ui.len(mode) + 2), fn(acc, page) {
      let #(frame, x) = acc
      let current = page == model.page
      let label =
        " "
        <> model.page_key(page)
        <> ":"
        <> string.lowercase(model.page_name(page))
        <> " "
      let ink = case current {
        True -> ink(d.on_accent) |> on(d.accent2) |> ui.bold
        False -> ink(d.ink) |> on(bar)
      }
      let frame =
        ui.text(frame, x, 62, label, ink)
        |> ui.hot(x, 62, ui.len(label), 1, model.Go(page))
      #(frame, x + ui.len(label) + 1)
    }).0
  let right = case model.user {
    Some(#(email, organisation)) -> email <> " @ " <> organisation <> " "
    None -> "not signed in "
  }
  let frame =
    ui.text(frame, 240 - ui.len(right), 62, right, ink(d.muted) |> on(bar))
  case model.user {
    Some(_) ->
      frame |> ui.hot(240 - ui.len(right), 62, ui.len(right), 1, model.SignOut)
    None ->
      frame
      |> ui.hot(
        240 - ui.len(right),
        62,
        ui.len(right),
        1,
        model.Auth(model.SignIn),
      )
  }
}

fn mode_word(mode) {
  case mode {
    model.SignIn -> "IN"
    model.SignUp -> "UP"
  }
}

fn hints(frame: Frame, model: Model, y: Int) -> Frame {
  let d = frame.design
  let entries = case model.focus, model.page {
    Some(model.Draft), _ -> [
      #("enter", "run"),
      #("↑", "earlier"),
      #("esc", "leave the terminal"),
      #("ctrl+l", "clear"),
    ]
    Some(_), _ -> [
      #("tab", "next"),
      #("shift+tab", "back"),
      #("enter", "continue"),
      #("esc", "leave the form"),
    ]
    None, _ -> [
      #("h b t p d", "pages"),
      #("l", "sign in"),
      #("u", "sign up"),
      #("tab", "form"),
      #("j k", "choose"),
      #("[ ]", "design"),
    ]
  }
  let entries = case model.focus, model.page {
    None, model.Pricing -> list.append(entries, [#("y", "yearly")])
    _, _ -> entries
  }
  let frame =
    ui.keys(frame, 2, y, entries, ink(d.accent) |> ui.bold, ink(d.muted))
  let label =
    string.lowercase(d.name) <> "  " <> int.to_string(model.design + 1) <> "/10"
  ui.text(frame, 238 - ui.len(label), y, label, ink(d.muted))
}

fn ellipsis(s: String, w: Int) -> String {
  case ui.len(s) > w {
    True -> string.slice(s, 0, w - 1) <> "…"
    False -> s
  }
}

// --- Signing in and up ------------------------------------------------------

/// Rows the form or the account takes.
pub fn auth_height(model: Model) -> Int {
  case model.user, model.mode {
    Some(_), _ -> 8
    None, model.SignIn -> 13
    None, model.SignUp -> 16
  }
}

fn focused(model: Model, f: model.Focus) -> Bool {
  model.focus == Some(f)
}

/// The form to sign in or up, or the signed in account, at a width.
pub fn auth(frame: Frame, x: Int, y: Int, w: Int, model: Model) -> Frame {
  let d = frame.design
  case model.user {
    Some(#(email, organisation)) -> {
      let frame =
        frame
        |> ui.text(x, y, "Signed in", ink(d.ink) |> ui.bold)
        |> ui.text(x, y + 2, email, ink(d.accent) |> ui.bold)
        |> ui.text(x, y + 3, "organisation " <> organisation, ink(d.muted))
      let #(frame, bw) =
        ui.button(
          frame,
          x,
          y + 5,
          "Open boxes →",
          Primary,
          False,
          model.Go(model.Boxes),
        )
      ui.button(
        frame,
        x + bw + 2,
        y + 5,
        "Sign out",
        Secondary,
        False,
        model.SignOut,
      ).0
    }
    None -> {
      let tab = fn(frame, tx, label, mode) {
        let active = model.mode == mode
        let ink = case active {
          True -> ink(d.ink) |> ui.bold |> ui.underlined
          False -> ink(d.muted)
        }
        frame
        |> ui.text(tx, y, label, ink)
        |> ui.hot(tx, y, ui.len(label), 1, model.Auth(mode))
      }
      let frame =
        frame
        |> tab(x, "Sign in", model.SignIn)
        |> ui.text(x + 9, y, "·", ink(d.muted))
        |> tab(x + 11, "Create account", model.SignUp)
      let frame =
        ui.field(
          frame,
          x:,
          y: y + 2,
          w:,
          label: "Email",
          value: model.email,
          secret: False,
          focused: focused(model, model.Email),
          placeholder: "you@example.com",
          action: model.Focus(model.Email),
        )
      let frame =
        ui.field(
          frame,
          x:,
          y: y + 5,
          w:,
          label: "Password",
          value: model.password,
          secret: True,
          focused: focused(model, model.Password),
          placeholder: "at least 8 characters",
          action: model.Focus(model.Password),
        )
      let #(frame, next) = case model.mode {
        model.SignIn -> #(frame, y + 8)
        model.SignUp -> #(
          ui.field(
            frame,
            x:,
            y: y + 8,
            w:,
            label: "Organisation",
            value: model.organisation,
            secret: False,
            focused: focused(model, model.Organisation),
            placeholder: "acme",
            action: model.Focus(model.Organisation),
          ),
          y + 11,
        )
      }
      let #(label, other) = case model.mode {
        model.SignIn -> #("Sign in →", "New here? Create an account")
        model.SignUp -> #("Create account →", "Have an account? Sign in")
      }
      let frame =
        ui.button(
          frame,
          x,
          next + 1,
          label,
          Primary,
          focused(model, model.Submit),
          model.SubmitAuth,
        ).0
      let frame =
        ui.button(
          frame,
          x - 2,
          next + 3,
          other,
          Quiet,
          focused(model, model.Switch),
          model.Auth(case model.mode {
            model.SignIn -> model.SignUp
            model.SignUp -> model.SignIn
          }),
        ).0
      case model.problem {
        Some(problem) ->
          ui.text(
            frame,
            x,
            next + 4,
            ellipsis(problem, w),
            ink(d.accent2) |> ui.bold,
          )
        None -> frame
      }
    }
  }
}

/// The form in a card of the design's style, the card is `w` wide.
fn auth_card(frame: Frame, x, y, w, model: Model) -> Frame {
  let h = auth_height(model) + 3
  frame
  |> ui.card(x, y, w, h)
  |> auth(x + 4, y + 2, w - 8, model)
}

// --- Home -------------------------------------------------------------------

fn home(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  case d.login {
    design.Centered -> home_centred(frame, a, model)
    design.TopRight -> home_top_right(frame, a, model)
    design.Modal -> home_modal(frame, a)
    design.BottomLeft -> home_bottom_left(frame, a, model)
    design.TopLeft -> home_top_left(frame, a, model)
    design.BottomRight -> home_bottom_right(frame, a, model)
    design.Inline -> home_inline(frame, a, model)
    design.Drawer -> home_drawer(frame, a)
    design.InTile -> home_in_tile(frame, a, model)
    design.CommandBar -> home_console(frame, a)
  }
}

const entries = [
  #("09:00", "schedule", "report.eyg ran in 41ms"),
  #("09:12", "terminal", "t-81 resumed after a deploy"),
  #("10:03", "box", "website moved to rev 17"),
  #("10:05", "chat", "llama ran 3 tool calls"),
  #("11:30", "terminal", "let total = 1290"),
  #("12:00", "schedule", "backup.eyg ran in 2.3s"),
]

/// What happened in an organisation today, each line coloured by what it came from.
fn journal(frame: Frame, x, y, w) -> Frame {
  let d = frame.design
  list.index_fold(entries, frame, fn(frame, entry, i) {
    let #(time, kind, what) = entry
    let color = case kind {
      "schedule" -> d.accent
      "terminal" -> d.accent2
      "box" -> d.grade(canvas.hex("#1c9c9a"))
      _ -> d.grade(canvas.hex("#f7a733"))
    }
    frame
    |> ui.text(x, y + i * 2, time, ink(d.muted))
    |> ui.text(x + 7, y + i * 2, kind, ink(color) |> ui.bold)
    |> ui.text(x + 17, y + i * 2, ellipsis(what, w - 17), ink(d.ink))
  })
}

/// Three steps to start, numbered in tiles of the wall.
fn steps(frame: Frame, x, y, w) -> Frame {
  let d = frame.design
  [
    #(
      "Make an account",
      "an email, a password and a name for your organisation",
    ),
    #("Make a box", "a versioned file system that is yours"),
    #("Start a terminal", "type EYG, close the tab, come back tomorrow"),
  ]
  |> list.index_fold(frame, fn(frame, step, i) {
    let sy = y + i * 5
    frame
    |> ui.swatch(x, sy, 5, 3, feature_fill(d, i), canvas.straight)
    |> ui.text(
      x + 2,
      sy + 1,
      int.to_string(i + 1),
      ink(canvas.hex("#ffffff")) |> ui.bold,
    )
    |> ui.text(x + 7, sy, step.0, ink(d.ink) |> ui.bold)
    |> fn(frame) {
      ui.paragraph(frame, x + 7, sy + 1, w - 7, step.1, ink(d.muted)).0
    }
  })
}

fn tagline(frame: Frame, x, y, w) -> #(Frame, Int) {
  let d = frame.design
  ui.paragraph(frame, x, y, w, d.tagline, ink(d.muted))
}

fn home_centred(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let #(frame, rows) = centred_headline(frame, a.x, a.w, a.y + 2, 1)
  let frame =
    ui.centred(frame, a.x, a.w, a.y + rows + 2, d.tagline, ink(d.muted))
  let top = a.y + rows + 4
  let h = a.h - rows - 4
  let frame = wall_unmarked(frame, a.x, top, a.w, h)
  let cw = 56
  let ch = auth_height(model) + 3
  let frame =
    auth_card(
      frame,
      a.x + { a.w - cw } / 2,
      top + { h - ch } / 2 - 2,
      cw,
      model,
    )
  let frame =
    ui.text(frame, a.x + 4, top + 2, "WHAT YOU GET", ink(d.muted) |> ui.bold)
  let frame = feature_list(frame, a.x + 4, top + 4, 50).0
  let frame =
    ui.text(
      frame,
      a.x + a.w - 54,
      top + 2,
      "TODAY IN THE JOURNAL",
      ink(d.muted) |> ui.bold,
    )
  journal(frame, a.x + a.w - 54, top + 4, 50)
}

fn home_top_right(frame: Frame, a: Area, model: Model) -> Frame {
  let cw = 58
  let frame = auth_card(frame, a.x + a.w - cw - 2, a.y + 1, cw, model)
  let #(frame, rows) = headline(frame, a.x + 4, a.y + 2, 2)
  let x = a.x + 4
  let top = a.y + rows + 4
  let #(frame, used) = tagline(frame, x, top, 70)
  let y = top + used + 1
  let #(frame, bw) =
    ui.button(
      frame,
      x,
      y,
      "Start a terminal",
      Primary,
      False,
      model.Go(model.Terminal),
    )
  let frame =
    ui.button(
      frame,
      x + 2 + bw,
      y,
      "Read the docs",
      Secondary,
      False,
      model.Go(model.Docs),
    ).0
  let frame = feature_list(frame, x, y + 4, 74).0
  let art_x = a.x + 86
  wall_in(frame, art_x, top - 1, a.x + a.w - art_x - 1, a.y + a.h - top + 1)
}

fn home_modal(frame: Frame, a: Area) -> Frame {
  let d = frame.design
  let #(frame, rows) = centred_headline(frame, a.x, a.w, a.y + 2, 2)
  let frame =
    ui.centred(frame, a.x, a.w, a.y + rows + 2, d.tagline, ink(d.muted))
  let y = a.y + rows + 4
  let w1 = ui.button_width("Get started")
  let w2 = ui.button_width("Sign in")
  let x = a.x + { a.w - w1 - w2 - 2 } / 2
  let frame =
    ui.button(
      frame,
      x,
      y,
      "Get started",
      Primary,
      False,
      model.Auth(model.SignUp),
    ).0
  let frame =
    ui.button(
      frame,
      x + w1 + 2,
      y,
      "Sign in",
      Secondary,
      False,
      model.Auth(model.SignIn),
    ).0
  let top = y + 3
  let h = a.y + a.h - top
  let art = 120
  let frame = wall_in(frame, a.x + { a.w - art } / 2, top, art, h)
  let side = { a.w - art } / 2 - 8
  let frame = feature_pair(frame, a.x + 4, top + 6, side, 0)
  feature_pair(frame, a.x + a.w - side - 4, top + 6, side, 2)
}

fn feature_pair(frame: Frame, x, y, w, from: Int) -> Frame {
  let d = frame.design
  list.drop(features, from)
  |> list.take(2)
  |> list.index_fold(frame, fn(frame, feature, i) {
    let fy = y + i * 14
    let frame =
      ui.swatch(
        frame,
        x,
        fy,
        w,
        3,
        feature_fill(d, from + i),
        canvas.Edges(False, False, False, True),
      )
    let frame = ui.text(frame, x, fy + 4, feature.0, ink(d.ink) |> ui.bold)
    ui.paragraph(frame, x, fy + 5, w, feature.1, ink(d.muted)).0
  })
}

fn home_bottom_left(frame: Frame, a: Area, model: Model) -> Frame {
  let art = 140
  let frame = wall_in(frame, a.x + a.w - art, a.y, art, a.h)
  let left = a.w - art - 6
  let #(frame, rows) = headline(frame, a.x + 4, a.y + 2, 1)
  let #(frame, used) = tagline(frame, a.x + 4, a.y + rows + 3, left)
  let y = a.y + rows + used + 4
  let #(frame, bw) =
    ui.button(
      frame,
      a.x + 4,
      y,
      "Start a terminal",
      Primary,
      False,
      model.Go(model.Terminal),
    )
  let frame =
    ui.button(
      frame,
      a.x + 6 + bw,
      y,
      "See the plans",
      Secondary,
      False,
      model.Go(model.Pricing),
    ).0
  let frame = feature_list(frame, a.x + 4, y + 3, left).0
  let cw = 60
  let ch = auth_height(model) + 3
  auth_card(frame, a.x + 2, a.y + a.h - ch - 1, cw, model)
}

fn home_top_left(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let cw = 58
  let frame = auth_card(frame, a.x + 2, a.y + 1, cw, model)
  let right = a.x + cw + 8
  let #(frame, rows) = headline(frame, right, a.y + 2, 2)
  let #(frame, used) = tagline(frame, right, a.y + rows + 3, 90)
  let top = a.y + rows + used + 5
  let frame =
    ui.text(
      frame,
      right,
      top + 1,
      "Start in three steps",
      ink(d.ink) |> ui.bold,
    )
  let frame = steps(frame, right, top + 3, 52)
  let art_x = right + 58
  let frame =
    wall_in(frame, art_x, top - 1, a.x + a.w - art_x, a.y + a.h - top + 1)
  let fy = a.y + auth_height(model) + 7
  let frame =
    ui.text(frame, a.x + 4, fy, "What is in a box?", ink(d.ink) |> ui.bold)
  feature_list(frame, a.x + 4, fy + 2, cw - 4).0
}

fn home_bottom_right(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let #(frame, rows) = headline(frame, a.x + 4, a.y + 2, 2)
  let #(frame, used) = tagline(frame, a.x + 4, a.y + rows + 3, 100)
  let art_x = 124
  let frame = wall_in(frame, art_x, a.y + 1, a.x + a.w - art_x - 1, 38)
  let grid = a.y + rows + used + 5
  let frame = ui.rule(frame, a.x + 4, grid, 112, d.ink)
  let frame =
    list.index_fold(features, frame, fn(frame, feature, i) {
      let cx = a.x + 4 + { i % 2 } * 58
      let cy = grid + 2 + { i / 2 } * 9
      let frame =
        ui.text(
          frame,
          cx,
          cy,
          "0" <> int.to_string(i + 1),
          ink(case i % 3 {
            0 -> d.accent
            1 -> d.accent2
            _ -> d.grade(canvas.hex("#e9f53c"))
          })
            |> ui.bold,
        )
      let frame =
        ui.text(
          frame,
          cx + 4,
          cy,
          string.uppercase(feature.0),
          ink(d.ink) |> ui.bold,
        )
      ui.paragraph(frame, cx + 4, cy + 1, 50, feature.1, ink(d.muted)).0
    })
  let cw = 60
  let ch = auth_height(model) + 3
  auth_card(frame, a.x + a.w - cw - 2, a.y + a.h - ch - 1, cw, model)
}

fn home_inline(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let art = 92
  let frame =
    ui.picture(
      frame,
      a.x + a.w - art,
      a.y,
      art,
      a.h,
      wall(d, False),
      canvas.contain(collage.workshop, art, a.h),
    )
  let x = a.x + 5
  let #(frame, rows) = headline(frame, x, a.y + 3, 2)
  let #(frame, used) = tagline(frame, x, a.y + rows + 4, 100)
  let fy = a.y + rows + used + 6
  let frame = ui.rule(frame, x, fy, 104, d.line)
  let frame = case model.user {
    Some(_) -> auth(frame, x, fy + 2, 60, model)
    None -> inline_form(frame, x, fy + 2, model)
  }
  feature_columns(frame, x, fy + 12, 110, 2)
}

/// Signing up in the page: the fields side by side under the headline.
fn inline_form(frame: Frame, x, y, model: Model) -> Frame {
  let d = frame.design
  let title = case model.mode {
    model.SignIn -> "Welcome back. Sign in to your workshop"
    model.SignUp -> "Make an account, it takes a minute"
  }
  let frame = ui.text(frame, x, y, title, ink(d.ink) |> ui.bold)
  let frame =
    ui.field(
      frame,
      x:,
      y: y + 2,
      w: 40,
      label: "Email",
      value: model.email,
      secret: False,
      focused: focused(model, model.Email),
      placeholder: "you@example.com",
      action: model.Focus(model.Email),
    )
  let frame =
    ui.field(
      frame,
      x: x + 43,
      y: y + 2,
      w: 28,
      label: "Password",
      value: model.password,
      secret: True,
      focused: focused(model, model.Password),
      placeholder: "8 or more",
      action: model.Focus(model.Password),
    )
  let frame = case model.mode {
    model.SignUp ->
      ui.field(
        frame,
        x: x + 74,
        y: y + 2,
        w: 28,
        label: "Organisation",
        value: model.organisation,
        secret: False,
        focused: focused(model, model.Organisation),
        placeholder: "acme",
        action: model.Focus(model.Organisation),
      )
    model.SignIn -> frame
  }
  let label = case model.mode {
    model.SignIn -> "Sign in →"
    model.SignUp -> "Create account →"
  }
  let #(frame, bw) =
    ui.button(
      frame,
      x,
      y + 5,
      label,
      Primary,
      focused(model, model.Submit),
      model.SubmitAuth,
    )
  let other = case model.mode {
    model.SignIn -> #("or create an account", model.SignUp)
    model.SignUp -> #("or sign in", model.SignIn)
  }
  let frame =
    ui.button(
      frame,
      x + bw + 1,
      y + 5,
      other.0,
      Quiet,
      focused(model, model.Switch),
      model.Auth(other.1),
    ).0
  case model.problem {
    Some(problem) ->
      ui.text(frame, x, y + 7, problem, ink(d.accent2) |> ui.bold)
    None -> frame
  }
}

fn home_drawer(frame: Frame, a: Area) -> Frame {
  let art = 146
  let frame = wall_in(frame, a.x + a.w - art, a.y + 1, art, a.h - 2)
  let x = a.x + 5
  let w = a.w - art - 8
  let #(frame, rows) = headline(frame, x, a.y + 4, 1)
  let #(frame, used) = tagline(frame, x, a.y + rows + 5, w)
  let y = a.y + rows + used + 7
  let #(frame, bw) =
    ui.button(frame, x, y, "Sign in", Primary, False, model.Auth(model.SignIn))
  let frame =
    ui.button(
      frame,
      x + bw + 2,
      y,
      "Create account",
      Secondary,
      False,
      model.Auth(model.SignUp),
    ).0
  feature_list(frame, x, y + 4, w).0
}

fn home_in_tile(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let #(frame, rows) = centred_headline(frame, a.x, a.w, a.y + 1, 1)
  let frame =
    ui.centred(frame, a.x, a.w, a.y + rows + 1, d.tagline, ink(d.muted))
  let top = a.y + rows + 3
  let h = a.h - rows - 3
  let art = 136
  let ax = a.x + { a.w - art } / 2
  let view = canvas.contain(collage.whole, art, h)
  let frame = ui.picture(frame, ax, top, art, h, wall(d, False), view)
  // The tile under the name becomes the form, it is where the mark hangs.
  let #(tx, ty) = to_cell(view, ax, top, art, h, 640.0, 392.0)
  let tw = 62
  let th = auth_height(model) + 3
  let frame =
    ui.panel(frame, tx, ty, tw, th, design.Solid, d.ink, d.panel)
    |> auth(tx + 4, ty + 2, tw - 8, model)
  let side = ax - 6
  let frame =
    ui.text(frame, a.x + 3, top + 4, "WHAT YOU GET", ink(d.muted) |> ui.bold)
  let frame = feature_list(frame, a.x + 3, top + 6, side).0
  let rx = ax + art + 3
  let frame = ui.text(frame, rx, top + 4, "MADE TODAY", ink(d.muted) |> ui.bold)
  list.index_fold(box_names, frame, fn(frame, name, i) {
    let y = top + 6 + i * 3
    frame
    |> ui.swatch(rx, y, 3, 2, box_fill(d, i), canvas.straight)
    |> ui.text(rx + 5, y, name, ink(d.ink) |> ui.bold)
    |> ui.text(
      rx + 5,
      y + 1,
      "rev " <> int.to_string(revision(i)),
      ink(d.muted),
    )
  })
}

/// The cell of a point of the picture drawn in a rectangle with a view.
fn to_cell(view: canvas.View, x, y, w, h, px: Float, py: Float) -> #(Int, Int) {
  let cx = { px -. view.x } /. view.w *. int.to_float(w)
  let cy = { py -. view.y } /. view.h *. int.to_float(h)
  #(x + float.truncate(float.floor(cx)), y + float.truncate(float.floor(cy)))
}

fn home_console(frame: Frame, a: Area) -> Frame {
  let d = frame.design
  let frame =
    ui.letters(frame, a.x + 4, a.y + 2, "> EYG CLOUD_", 2, d.headline_fill).0
  let frame = ui.text(frame, a.x + 4, a.y + 11, d.tagline, ink(d.muted))
  let art = 128
  let frame = wall_in(frame, a.x + a.w - art - 2, a.y + 12, art, a.h - 13)
  let y = a.y + 15
  let commands = [
    #("eyg box new home", "a versioned file system, yours"),
    #("eyg terminal home", "a durable session in it"),
    #("let x = 41", "survives restarts"),
    #("eyg schedule '0 9 * * *' report.eyg", "wakes up every morning"),
    #("eyg chat home", "an llm whose tools run in terminals"),
  ]
  let frame =
    list.index_fold(commands, frame, fn(frame, c, i) {
      let cy = y + i * 3
      frame
      |> ui.text(a.x + 4, cy, "$", ink(d.accent))
      |> ui.text(a.x + 6, cy, c.0, ink(d.ink) |> ui.bold)
      |> ui.text(a.x + 6, cy + 1, "# " <> c.1, ink(d.muted))
    })
  let y = y + 16
  let frame = ui.text(frame, a.x + 4, y, "press", ink(d.muted))
  let frame =
    ui.text(
      frame,
      a.x + 10,
      y,
      " l ",
      ink(d.on_accent) |> on(d.accent) |> ui.bold,
    )
    |> ui.hot(a.x + 10, y, 3, 1, model.Auth(model.SignIn))
  let frame = ui.text(frame, a.x + 14, y, "to sign in or", ink(d.muted))
  let frame =
    ui.text(
      frame,
      a.x + 28,
      y,
      " u ",
      ink(d.on_accent) |> on(d.accent2) |> ui.bold,
    )
    |> ui.hot(a.x + 28, y, 3, 1, model.Auth(model.SignUp))
  let frame =
    ui.text(
      frame,
      a.x + 32,
      y,
      "to make an account, the status line asks the rest",
      ink(d.muted),
    )
  let frame =
    ui.text(
      frame,
      a.x + 4,
      y + 4,
      "$ eyg journal --today",
      ink(d.ink) |> ui.bold,
    )
  journal(frame, a.x + 6, y + 6, 70)
}

// --- Overlays ---------------------------------------------------------------

fn overlay(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  case model.open, d.login {
    True, design.Modal -> {
      let frame = ui.scrim(frame, 0, 0, 240, 64, d.page, 0.62)
      let w = 64
      let h = auth_height(model) + 7
      let x = { 240 - w } / 2
      let y = { 64 - h } / 2
      let frame = ui.card(frame, x, y, w, h)
      let frame =
        ui.text(
          frame,
          x + 4,
          y + 2,
          "Welcome to EYG cloud",
          ink(d.ink) |> ui.bold,
        )
      let frame =
        ui.text(frame, x + w - 7, y + 2, "esc ✕", ink(d.muted))
        |> ui.hot(x + w - 7, y + 2, 5, 1, model.CloseAuth)
      let frame =
        ui.swatch(
          frame,
          x + 4,
          y + 3,
          w - 8,
          1,
          feature_fill(d, 3),
          canvas.straight,
        )
      auth(frame, x + 4, y + 5, w - 8, model)
    }
    True, design.Drawer -> {
      let w = 64
      let x = 240 - w
      let frame = ui.scrim(frame, 0, 0, x, 64, d.page, 0.55)
      let frame = ui.fill(frame, x, 0, w, 64, d.panel)
      let frame =
        canvas.count(64)
        |> list.fold(frame, fn(frame, y) {
          ui.text(frame, x, y, "│", ink(d.line))
        })
      let frame =
        crop(frame, x + 1, 0, w - 1, 12, collage.sunset_corner, 0.5, 0.5)
      let frame =
        ui.text(frame, x + 5, 14, "Welcome back", ink(d.ink) |> ui.bold)
      let frame =
        ui.text(frame, x + w - 8, 14, "esc ✕", ink(d.muted))
        |> ui.hot(x + w - 8, 14, 5, 1, model.CloseAuth)
      auth(frame, x + 5, 17, w - 10, model)
    }
    True, design.CommandBar -> command_prompt(frame, model)
    _, _ -> frame
  }
}

fn command_prompt(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  let y = 54
  let frame = ui.fill(frame, 0, y, 240, 8, d.panel)
  let frame = ui.rule(frame, 0, y, 240, d.accent)
  let #(title, command) = case model.mode {
    model.SignIn -> #("sign in", "eyg login")
    model.SignUp -> #("make an account", "eyg signup")
  }
  let frame =
    frame
    |> ui.text(2, y + 1, ":" <> command, ink(d.accent) |> ui.bold)
    |> ui.text(
      4 + ui.len(command),
      y + 1,
      "# " <> title <> ", tab moves between the questions, esc closes",
      ink(d.muted),
    )
    |> ui.text(234, y + 1, "esc", ink(d.muted))
    |> ui.hot(234, y + 1, 3, 1, model.CloseAuth)
  let prompt = fn(frame, x, w, label, value, secret, f, placeholder) {
    ui.field(
      frame,
      x:,
      y: y + 3,
      w:,
      label: label <> " ›",
      value:,
      secret:,
      focused: focused(model, f),
      placeholder:,
      action: model.Focus(f),
    )
  }
  let frame =
    prompt(
      frame,
      2,
      50,
      "email",
      model.email,
      False,
      model.Email,
      "you@example.com",
    )
  let frame =
    prompt(
      frame,
      56,
      36,
      "password",
      model.password,
      True,
      model.Password,
      "8 or more",
    )
  let #(frame, x) = case model.mode {
    model.SignUp -> #(
      prompt(
        frame,
        96,
        30,
        "organisation",
        model.organisation,
        False,
        model.Organisation,
        "acme",
      ),
      130,
    )
    model.SignIn -> #(frame, 96)
  }
  let #(frame, bw) =
    ui.button(
      frame,
      x,
      y + 4,
      "enter ↵",
      Primary,
      focused(model, model.Submit),
      model.SubmitAuth,
    )
  let other = case model.mode {
    model.SignIn -> #("u: make an account instead", model.SignUp)
    model.SignUp -> #("l: sign in instead", model.SignIn)
  }
  let frame =
    ui.button(
      frame,
      x + bw + 2,
      y + 4,
      other.0,
      Quiet,
      focused(model, model.Switch),
      model.Auth(other.1),
    ).0
  case model.problem {
    Some(problem) ->
      ui.text(frame, 2, y + 6, "! " <> problem, ink(d.accent2) |> ui.bold)
    None -> frame
  }
}

// --- Boxes ------------------------------------------------------------------

const box_names = ["home", "website", "scraper", "notes", "experiments"]

fn revision(i: Int) -> Int {
  case i {
    0 -> 42
    1 -> 17
    2 -> 8
    3 -> 103
    _ -> 61
  }
}

fn box_fill(d: Design, i: Int) -> canvas.Fill {
  let stops = case i % 5 {
    0 -> ["#3b2de8", "#c774f2", "#f04c84"]
    1 -> ["#ee3f7e", "#f2694f", "#f7a733"]
    2 -> ["#167c99", "#25a88a", "#5acb4f"]
    3 -> ["#e9f53c", "#5db2f0", "#3e86ee"]
    _ -> ["#d8338c", "#9b3aa0", "#1c9c9a"]
  }
  canvas.grade_fill(canvas.linear(list.map(stops, canvas.hex), 60.0), d.grade)
}

/// A part of the wall for each box, so every box has its own picture.
fn box_view(i: Int) -> canvas.View {
  case i % 5 {
    0 -> View(330.0, 330.0, 1170.0, 400.0)
    1 -> View(500.0, 130.0, 800.0, 300.0)
    2 -> View(300.0, 660.0, 1200.0, 300.0)
    3 -> View(560.0, 720.0, 940.0, 430.0)
    _ -> View(160.0, 240.0, 700.0, 900.0)
  }
}

fn page_title(frame: Frame, a: Area, title: String, sub: String) -> Frame {
  let d = frame.design
  let #(frame, w) =
    ui.letters(frame, a.x + 3, a.y + 1, title, 1, d.headline_fill)
  ui.text(frame, a.x + 3 + w + 3, a.y + 3, sub, ink(d.muted))
}

fn boxes(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let organisation = case model.user {
    Some(#(_, organisation)) -> organisation
    None -> "demo, sign in to see your own"
  }
  let frame = page_title(frame, a, "BOXES", "organisation " <> organisation)
  let frame =
    ui.button(
      frame,
      a.x + a.w - 16,
      a.y + 2,
      "+ New box",
      Primary,
      False,
      model.Select(model.selected),
    ).0
  let list_w = 58
  let top = a.y + 6
  let selected = model.selected % list.length(box_names)
  let frame =
    list.index_fold(box_names, frame, fn(frame, name, i) {
      let y = top + i * 4
      let current = i == selected
      let frame = case current {
        True ->
          frame
          |> ui.fill(a.x + 2, y, list_w, 3, d.field)
          |> ui.text(a.x + 2, y, "▌", ink(d.accent))
          |> ui.text(a.x + 2, y + 1, "▌", ink(d.accent))
          |> ui.text(a.x + 2, y + 2, "▌", ink(d.accent))
        False -> frame
      }
      frame
      |> ui.swatch(a.x + 4, y, 6, 3, box_fill(d, i), canvas.straight)
      |> ui.text(a.x + 12, y, name, ink(d.ink) |> ui.bold)
      |> ui.text(
        a.x + 12,
        y + 1,
        "rev "
          <> int.to_string(revision(i))
          <> " · "
          <> int.to_string(i % 3 + 1)
          <> " terminals · edited "
          <> int.to_string(i * 7 + 3)
          <> "m ago",
        ink(d.muted),
      )
      |> ui.text(
        a.x + 12,
        y + 2,
        "bafy" <> string.slice("rei3kqx7hd2m4c6lw", i, 8) <> "…",
        ink(canvas.mix(d.muted, d.page, 0.3)),
      )
      |> ui.hot(a.x + 2, y, list_w, 3, model.Select(i))
    })
  let frame =
    ui.text(
      frame,
      a.x + 4,
      top + 21,
      "j k choose   enter open a terminal",
      ink(d.muted),
    )
  let frame = section(frame, a.x + 4, top + 25, list_w - 4, "ACTIVITY", [])
  let frame = journal(frame, a.x + 4, top + 27, list_w - 4)
  // The selected box
  let x = a.x + list_w + 6
  let w = a.x + a.w - x - 3
  let h = a.h - 7
  let frame = ui.card(frame, x, top, w, h)
  let frame =
    crop(frame, x + 1, top + 1, w - 2, 14, box_view(selected), 0.5, 0.5)
  let name = list.drop(box_names, selected) |> list.first |> unwrap("home")
  let frame =
    ui.letters(
      frame,
      x + 4,
      top + 17,
      string.uppercase(name),
      1,
      d.headline_fill,
    ).0
  let frame =
    ui.text(
      frame,
      x + 4,
      top + 22,
      "revision "
        <> int.to_string(revision(selected))
        <> "   root bafyrei3kqx7hd2m4…   every .eyg file type checks ✓",
      ink(d.muted),
    )
  let #(frame, bw) =
    ui.button(
      frame,
      x + 4,
      top + 24,
      "Open terminal",
      Primary,
      False,
      model.Go(model.Terminal),
    )
  let #(frame, bw2) =
    ui.button(
      frame,
      x + 6 + bw,
      top + 24,
      "Chat",
      Secondary,
      False,
      model.Go(model.Terminal),
    )
  let frame =
    ui.button(
      frame,
      x + 8 + bw + bw2,
      top + 24,
      "Clone",
      Secondary,
      False,
      model.Select(selected),
    ).0
  let col = { w - 12 } / 3
  let frame =
    section(frame, x + 4, top + 27, col, "FILES", [
      "/index.eyg",
      "/site/index.html",
      "/skills/writing-skills/SKILL.md",
      "/data/" <> name <> ".json",
      "/README.md",
    ])
  let frame =
    section(frame, x + 8 + col, top + 27, col, "TERMINALS", [
      "t-" <> int.to_string(81 + selected) <> "  ready",
      "t-" <> int.to_string(64 + selected) <> "  halted",
      "chat  llama  replying…",
    ])
  let frame = section(frame, x + 12 + col * 2, top + 27, col, "REVISIONS", [])
  let frame =
    section(frame, x + 4, top + 37, col * 2 + 4, "SCHEDULES", [
      "0 9 * * *      report.eyg     next in 3h   last ran 41ms",
      "*/5 * * * *    ping.eyg       next in 2m   last ran 3ms",
      "0 0 * * 0      backup.eyg     next in 4d   last ran 2.3s",
    ])
  let frame =
    section(
      frame,
      x + 4,
      top + 44,
      w - 8,
      "LAST RUN  report.eyg  09:00",
      list.map(
        [
          #("perform Fetch(stats_request)", "200 in 31ms"),
          #("perform WriteFile(\"/data/" <> name <> ".json\")", "ok"),
          #("perform Log(\"report sent\")", "ok"),
        ],
        fn(step) { string.pad_end(step.0, 52, " ") <> step.1 },
      ),
    )
  let bars =
    [3, 5, 2, 7, 4, 8, 6, 9, 5, 7, 10, 6, 8, 11, 7, 9] |> list.take(col / 3)
  list.index_fold(bars, frame, fn(frame, b, i) {
    let bx = x + 12 + col * 2 + i * 3
    canvas.count(b)
    |> list.fold(frame, fn(frame, k) {
      let color =
        canvas.along(box_fill(d, selected).stops, int.to_float(k) /. 11.0)
      ui.fill(frame, bx, top + 41 - k, 2, 1, color)
    })
  })
}

fn unwrap(r: Result(a, Nil), default: a) -> a {
  case r {
    Ok(v) -> v
    Error(Nil) -> default
  }
}

fn section(frame: Frame, x, y, w, title: String, items: List(String)) -> Frame {
  let d = frame.design
  let frame = ui.text(frame, x, y, title, ink(d.muted) |> ui.bold)
  let frame = ui.rule(frame, x, y + 1, w, d.line)
  list.index_fold(items, frame, fn(frame, item, i) {
    ui.text(frame, x, y + 2 + i, ellipsis(item, w), ink(d.ink))
  })
}

// --- Terminal ---------------------------------------------------------------

fn terminal(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let frame =
    page_title(
      frame,
      a,
      "TERMINAL",
      "in home · revision 42 · variables survive restarts",
    )
  let top = a.y + 6
  let side = 50
  let w = a.w - side - 9
  let h = a.h - 7
  let dark =
    canvas.mix(d.ink, d.page, case design.is_dark(d) {
      True -> 0.92
      False -> 0.06
    })
  let text_ink = case design.is_dark(d) {
    True -> d.ink
    False -> d.page
  }
  let frame = ui.panel(frame, a.x + 3, top, w, h, d.border, d.line, dark)
  let lines =
    list.flat_map(model.transcript, fn(line) {
      [
        #("› " <> line.code, ink(text_ink) |> ui.bold),
        #(
          case line.ok {
            True -> "  " <> line.result
            False -> "  ! " <> line.result
          },
          ink(case line.ok, design.is_dark(d) {
            True, True -> d.accent
            True, False -> canvas.tint(d.accent, 0.5)
            False, True -> d.accent2
            False, False -> canvas.tint(d.accent2, 0.35)
          }),
        ),
        #("", ink(text_ink)),
      ]
    })
  let room = h - 5
  let lines = list.drop(lines, int.max(0, list.length(lines) - room))
  let frame =
    list.index_fold(lines, frame, fn(frame, line, i) {
      ui.text(frame, a.x + 6, top + 2 + i, ellipsis(line.0, w - 8), line.1)
    })
  let y = top + h - 3
  let frame =
    ui.rule(frame, a.x + 4, y - 1, w - 2, canvas.mix(dark, text_ink, 0.2))
  let typing = model.focus == Some(model.Draft)
  let frame =
    frame
    |> ui.text(a.x + 6, y, "›", ink(d.accent) |> ui.bold)
    |> ui.text(a.x + 8, y, model.draft, ink(text_ink))
  let frame = case typing, model.draft {
    True, _ ->
      ui.text(
        frame,
        a.x + 8 + ui.len(model.draft),
        y,
        " ",
        ink(dark) |> on(d.accent),
      )
    False, "" ->
      ui.text(
        frame,
        a.x + 8,
        y,
        "click or press enter to type EYG, try  !int_multiply(6, 7)",
        ink(canvas.mix(text_ink, dark, 0.5)),
      )
    False, _ -> frame
  }
  let frame = ui.hot(frame, a.x + 3, top, w, h, model.Focus(model.Draft))
  // Beside the terminal
  let sx = a.x + a.w - side - 3
  let frame = crop(frame, sx, top, side, 12, collage.centre, 0.5, 0.4)
  let names =
    list.filter_map(model.transcript, fn(line) {
      case string.split_once(line.code, "=") {
        Ok(#("let " <> name, _)) if line.ok -> Ok(string.trim(name))
        _ -> Error(Nil)
      }
    })
  let frame =
    section(frame, sx, top + 14, side, "VARIABLES", case names {
      [] -> ["none yet, try  let x = 5"]
      _ -> names
    })
  section(frame, sx, top + 22, side, "TRY", [
    "!int_add(40, 2)",
    "let name = \"box\"",
    "!string_append(name, \"es\")",
    "{a: 1, b: \"two\"}",
    "[1, 2, 3]",
    "Ok(5)",
  ])
  |> ui.text(
    sx,
    top + 31,
    "Runs in the page with the EYG interpreter.",
    ink(d.muted),
  )
  |> ui.text(
    sx,
    top + 32,
    "Effects are not handled in the showcase.",
    ink(d.muted),
  )
}

// --- Pricing ----------------------------------------------------------------

fn pricing(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let frame =
    page_title(
      frame,
      a,
      "PLANS",
      "example plans for the design, not real prices",
    )
  let toggle_x = a.x + a.w - 30
  let frame =
    frame
    |> ui.text(toggle_x, a.y + 2, "monthly", case model.yearly {
      False -> ink(d.ink) |> ui.bold |> ui.underlined
      True -> ink(d.muted)
    })
    |> ui.hot(toggle_x, a.y + 2, 7, 1, model.Yearly(False))
    |> ui.text(toggle_x + 9, a.y + 2, "yearly −20%", case model.yearly {
      True -> ink(d.ink) |> ui.bold |> ui.underlined
      False -> ink(d.muted)
    })
    |> ui.hot(toggle_x + 9, a.y + 2, 11, 1, model.Yearly(True))
  let plans = [
    #("Hobby", 0, "For trying things", [
      "3 boxes",
      "1 terminal at a time",
      "Daily schedules",
      "Community help",
    ]),
    #("Team", 12, "Per person, per month", [
      "Unlimited boxes",
      "10 terminals at a time",
      "Schedules every minute",
      "Shared secrets",
      "Chats with an llm",
    ]),
    #("Organisation", 0, "Talk to us", [
      "Everything in team",
      "Your own region",
      "Audit of every effect",
      "Single sign on",
    ]),
  ]
  let top = a.y + 6
  let gap = 4
  let w = { a.w - 6 - gap * 2 } / 3
  let h = a.h - 8
  list.index_fold(plans, frame, fn(frame, plan, i) {
    let #(name, price, note, items) = plan
    let x = a.x + 3 + i * { w + gap }
    let frame = ui.card(frame, x, top, w, h)
    let frame =
      crop(frame, x + 1, top + 1, w - 2, 12, box_view(i * 2 + 1), 0.5, 0.5)
    let frame =
      ui.text(
        frame,
        x + 4,
        top + 15,
        string.uppercase(name),
        ink(d.ink) |> ui.bold,
      )
    let shown = case i, price, model.yearly {
      2, _, _ -> "TALK"
      _, 0, _ -> "FREE"
      _, p, True -> "$" <> int.to_string(p * 8 / 10)
      _, p, False -> "$" <> int.to_string(p)
    }
    let frame =
      ui.letters(frame, x + 4, top + 18, shown, 3, [d.accent, d.accent2]).0
    let frame =
      ui.text(
        frame,
        x + 4,
        top + 30,
        case i, model.yearly {
          1, True -> note <> ", paid yearly"
          _, _ -> note
        },
        ink(d.muted),
      )
    let frame = ui.rule(frame, x + 4, top + 32, w - 8, d.line)
    let frame =
      list.index_fold(items, frame, fn(frame, item, k) {
        frame
        |> ui.text(x + 4, top + 34 + k * 2, "•", ink(d.accent))
        |> ui.text(x + 6, top + 34 + k * 2, item, ink(d.ink))
      })
    let label = case i {
      0 -> "Start free"
      1 -> "Choose team"
      _ -> "Get in touch"
    }
    let kind = case i {
      1 -> Primary
      _ -> Secondary
    }
    ui.button(
      frame,
      x + 4,
      top + h - 4,
      label,
      kind,
      False,
      model.Auth(model.SignUp),
    ).0
  })
}

// --- Docs -------------------------------------------------------------------

const topics = [
  #(
    "Getting started",
    "Sign up to make an account and an organisation. Your organisation has boxes, each a versioned file system. Start a terminal in a box and type EYG, each submission runs to completion and its variables are kept.",
    "let greeting = \"hello\"\n!string_append(greeting, \", cloud\")",
  ),
  #(
    "Boxes",
    "A box only moves to a new root when every .eyg file in it type checks. Clone a box, or any revision of one, to try something without fear. Files are content addressed, so revisions share what did not change.",
    "POST /boxes            {\"name\": \"home\"}\nGET  /boxes/:id/files/*path\nPUT  /boxes/:id/files/*path",
  ),
  #(
    "Terminals",
    "A terminal keeps the variables of its submissions until it is cleared. Its journal records each segment of code, enough to resume it: after a restart the variables are found again by replaying the submissions with their recorded answers.",
    "POST /boxes/:id/terminals\nPOST /terminals/:id/submissions  {\"code\": \"1\"}\nPOST /terminals/:id/halt",
  ),
  #(
    "Effects",
    "EYG programs only touch the world through effects, and each effect is in the type of a program. A terminal handles them for you, a schedule runs with the effects you give it, nothing else.",
    "let now = perform Now({})\nperform Log(\"it is now\")",
  ),
  #(
    "API",
    "The API comes first, a client does everything through it. Every request except signing up and in needs a token, as Authorization: Bearer <token>.",
    "POST /access/sign_up  {\"email\", \"password\", \"organisation\"}\nPOST /access/sign_in  {\"email\", \"password\"}\nGET  /access/me",
  ),
]

fn docs(frame: Frame, a: Area, model: Model) -> Frame {
  let d = frame.design
  let side = 34
  let count = list.length(topics)
  let selected = model.selected % count
  let frame =
    ui.fill(frame, a.x, a.y, side, a.h, canvas.mix(d.page, d.panel, 0.6))
  let frame = ui.text(frame, a.x + 3, a.y + 2, "DOCS", ink(d.muted) |> ui.bold)
  let frame =
    list.index_fold(topics, frame, fn(frame, topic, i) {
      let y = a.y + 4 + i * 2
      let current = i == selected
      frame
      |> ui.text(
        a.x + 2,
        y,
        case current {
          True -> "▸"
          False -> " "
        },
        ink(d.accent),
      )
      |> ui.text(a.x + 4, y, topic.0, case current {
        True -> ink(d.accent) |> ui.bold
        False -> ink(d.ink)
      })
      |> ui.hot(a.x, y, side, 1, model.Select(i))
    })
  let frame = ui.text(frame, a.x + 3, a.y + a.h - 3, "j k move", ink(d.muted))
  let #(title, body, code) =
    list.drop(topics, selected) |> list.first |> unwrap(#("", "", ""))
  let x = a.x + side + 6
  let w = 104
  let frame =
    ui.letters(frame, x, a.y + 3, string.uppercase(title), 1, d.headline_fill).0
  let #(frame, rows) = ui.paragraph(frame, x, a.y + 9, w, body, ink(d.ink))
  let code_lines = string.split(code, "\n")
  let cy = a.y + 11 + rows
  let frame = ui.text(frame, x, cy, "EXAMPLE", ink(d.muted) |> ui.bold)
  let frame =
    ui.panel(
      frame,
      x,
      cy + 1,
      w,
      list.length(code_lines) + 4,
      d.border,
      d.line,
      d.field,
    )
  let frame =
    list.index_fold(code_lines, frame, fn(frame, line, i) {
      ui.text(frame, x + 3, cy + 3 + i, line, ink(d.ink))
    })
  let ny = cy + list.length(code_lines) + 7
  let #(frame, bw) =
    ui.button(
      frame,
      x,
      ny,
      "Try it in a terminal",
      Primary,
      False,
      model.Go(model.Terminal),
    )
  let next = { selected + 1 } % count
  let next_title =
    list.drop(topics, next)
    |> list.first
    |> unwrap(#("", "", ""))
    |> fn(t) { t.0 }
  let frame =
    ui.button(
      frame,
      x + bw + 2,
      ny,
      "Next: " <> next_title <> " →",
      Secondary,
      False,
      model.Select(next),
    ).0
  let frame = ui.text(frame, x, ny + 4, "RELATED", ink(d.muted) |> ui.bold)
  let frame = ui.rule(frame, x, ny + 5, w, d.line)
  let frame =
    list.index_fold(topics, frame, fn(frame, topic, i) {
      case i == selected {
        True -> frame
        False -> {
          let ry =
            ny
            + 6
            + case i > selected {
              True -> i - 1
              False -> i
            }
          frame
          |> ui.text(x, ry, "→ " <> topic.0, ink(d.accent))
          |> ui.text(x + 22, ry, ellipsis(topic.1, w - 22), ink(d.muted))
          |> ui.hot(x, ry, w, 1, model.Select(i))
        }
      }
    })
  // On the right, a part of the wall for each topic.
  let rx = x + w + 6
  let rw = a.x + a.w - rx - 3
  frame
  |> ui.text(rx, a.y + 3, "ON THIS PAGE", ink(d.muted) |> ui.bold)
  |> ui.text(rx, a.y + 5, "Overview", ink(d.accent))
  |> ui.text(rx, a.y + 6, "Example", ink(d.ink))
  |> ui.text(rx, a.y + 7, "Related", ink(d.ink))
  |> crop(rx, a.y + 10, rw, 30, box_view(selected), 0.5, 0.5)
}
