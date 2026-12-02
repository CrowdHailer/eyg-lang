//// The second series of designs: light pages drawn from the EYG brand, about people deciding what code may do.
////
//// Each page here is backed by the real language. Effects are found by type inference,
//// programs run with every effect stopped at a gate, and references are the CIDs of the code.

import gleam/dict
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import showcase/canvas.{type Rgb, hex}
import showcase/design.{type Design}
import showcase/forms
import showcase/gate
import showcase/inspect
import showcase/model.{type Model, type Rule, Deny, Mock, Pass}
import showcase/pea
import showcase/reference
import showcase/ui.{type Frame, Primary, Quiet, Secondary, ink, on}

// --- Colours ----------------------------------------------------------------

/// Colours a design uses beyond its interface palette.
pub type Tones {
  Tones(
    pass: Rgb,
    mock: Rgb,
    deny: Rgb,
    /// Ink on a rule's colour.
    on_rule: Rgb,
    /// Bright colours, for time, quilts and tiles.
    bright: List(Rgb),
    /// Soft partners of the bright colours, the same length.
    soft: List(Rgb),
    /// A highlight for text that needs a look.
    marker: Rgb,
  )
}

pub fn tones(d: Design) -> Tones {
  case d.login {
    design.Clipboard ->
      Tones(
        pass: hex("#0d7a45"),
        mock: hex("#8f6200"),
        deny: hex("#c2301a"),
        on_rule: hex("#ffffff"),
        bright: [
          hex("#16a34a"),
          hex("#6fcf3f"),
          hex("#ffcf3a"),
          hex("#ff7a45"),
          hex("#0d7a45"),
        ],
        soft: [
          hex("#dcf5e2"),
          hex("#ebf8d9"),
          hex("#fff4cf"),
          hex("#ffe5d8"),
          hex("#d5ece0"),
        ],
        marker: hex("#fff1a8"),
      )
    design.Signature ->
      Tones(
        pass: hex("#0e7346"),
        mock: hex("#6d3fd6"),
        deny: hex("#cf2f1d"),
        on_rule: hex("#ffffff"),
        bright: [hex("#2335f0"), hex("#11804f"), hex("#6d3fd6"), hex("#cf2f1d")],
        soft: [hex("#e3e6ff"), hex("#dcf2e7"), hex("#ebe3fb"), hex("#fbe1dd")],
        marker: hex("#fff07a"),
      )
    design.Dropdown ->
      Tones(
        pass: hex("#0f9a5c"),
        mock: hex("#f2b300"),
        deny: hex("#f2464e"),
        on_rule: hex("#10141c"),
        bright: [hex("#1f5fff"), hex("#0f9a5c"), hex("#f2b300"), hex("#e8333a")],
        soft: [hex("#dfe8ff"), hex("#d9f2e6"), hex("#fff2c7"), hex("#fde0e1")],
        marker: hex("#ffe58a"),
      )
    design.Aside ->
      Tones(
        pass: hex("#0f7a5f"),
        mock: hex("#9a5c00"),
        deny: hex("#c8254f"),
        on_rule: hex("#ffffff"),
        bright: [
          hex("#5b2cff"),
          hex("#2f6bff"),
          hex("#08a9d6"),
          hex("#12b886"),
          hex("#9bd12a"),
          hex("#f5b800"),
          hex("#ff7a2f"),
          hex("#ff3d7f"),
        ],
        soft: [
          hex("#ebe5ff"),
          hex("#e3ecff"),
          hex("#dcf4fb"),
          hex("#dcf6ee"),
          hex("#eef8d9"),
          hex("#fff4cc"),
          hex("#ffe9dc"),
          hex("#ffe1eb"),
        ],
        marker: hex("#fff3b0"),
      )
    _ ->
      Tones(
        pass: hex("#0f7a47"),
        mock: hex("#6d43d6"),
        deny: hex("#c62828"),
        on_rule: hex("#ffffff"),
        // The EYG website palette, brightened.
        bright: [
          hex("#14a5c4"),
          hex("#2fbf4a"),
          hex("#e3a018"),
          hex("#ff6b4a"),
          hex("#ff3fa0"),
          hex("#8b5cf6"),
        ],
        soft: [
          hex("#daf5f0"),
          hex("#e3fbd9"),
          hex("#fdf4c2"),
          hex("#ffe3d6"),
          hex("#ffe0f2"),
          hex("#ece6ff"),
        ],
        marker: hex("#fff1a8"),
      )
  }
}

pub fn nth(colors: List(Rgb), i: Int) -> Rgb {
  let n = list.length(colors)
  case list.drop(colors, { i % n + n } % n) {
    [c, ..] -> c
    [] -> hex("#000000")
  }
}

pub fn rule_color(t: Tones, rule: Rule) -> Rgb {
  case rule {
    Pass -> t.pass
    Mock -> t.mock
    Deny -> t.deny
  }
}

// --- Shared pieces -------------------------------------------------------------

/// Brand art for a space of any size: a quilt in the design's colours, with Penelopea when there is room.
pub fn patch(frame: Frame, x, y, w, h) -> Frame {
  let d = frame.design
  let t = tones(d)
  let ground = nth(t.soft, 0)
  let frame = ui.fill(frame, x, y, w, h, ground)
  let n = list.length(t.bright)
  let frame =
    list.fold(canvas.count({ h + 2 } / 3), frame, fn(frame, j) {
      list.fold(canvas.count({ w + 5 } / 6), frame, fn(frame, i) {
        let k = { i * 7 + j * 11 + i * j } % { n * 2 + 3 }
        let tx = x + i * 6
        let ty = y + j * 3
        let cw = int.min(6, x + w - tx)
        let ch = int.min(3, y + h - ty)
        case k < n, k < n * 2 {
          True, _ -> ui.fill(frame, tx, ty, cw, ch, nth(t.bright, k))
          _, True -> ui.fill(frame, tx, ty, cw, ch, nth(t.soft, k - n))
          _, _ -> frame
        }
      })
    })
  case h >= 10 && w >= 24 {
    False -> frame
    True -> {
      let s = int.min(h - 2, w / 2 - 2)
      let px = x + { w - 2 * s } / 2
      let py = y + { h - s } / 2
      frame
      |> ui.fill(px - 2, py - 1, 2 * s + 4, s + 2, d.page)
      |> ui.picture(
        px,
        py,
        2 * s,
        s,
        pea.plain(d.page),
        canvas.contain(pea.view(), 2 * s, s),
      )
    }
  }
}

/// The pea mark and the name, for the top bar.
pub fn logo(frame: Frame, x, y) -> Frame {
  let d = frame.design
  frame
  |> sprite(x, y, pea.mark, pea.mark_colors)
  |> ui.text(x + 14, y + 2, "EYG", ink(d.ink) |> ui.bold)
  |> ui.text(x + 18, y + 2, "cloud", ink(d.muted))
  |> ui.hot(x, y, 23, 5, model.Go(model.Home))
}

/// Pixel art from rows of letters, two rows to a cell. Letters without a colour are left alone.
pub fn sprite(
  frame: Frame,
  x: Int,
  y: Int,
  rows: List(String),
  colors: fn(String) -> Result(Rgb, Nil),
) -> Frame {
  let pixels = list.map(rows, string.to_graphemes)
  let h = list.length(pixels)
  let w = list.fold(pixels, 0, fn(m, r) { int.max(m, list.length(r)) })
  let at = fn(i, j) {
    case list.drop(pixels, j) {
      [row, ..] ->
        case list.drop(row, i) {
          [c, ..] -> colors(c)
          [] -> Error(Nil)
        }
      [] -> Error(Nil)
    }
  }
  let shapes = [
    fn(px: Float, py: Float, _unit, under) {
      case at(float.truncate(px), float.truncate(py)) {
        Ok(c) -> Some(c)
        Error(Nil) -> under
      }
    },
  ]
  let rows = { h + 1 } / 2
  ui.picture(
    frame,
    x,
    y,
    w,
    rows,
    shapes,
    canvas.View(0.0, 0.0, int.to_float(w), int.to_float(rows * 2)),
  )
}

/// A rule as a small coloured label.
pub fn pill(frame: Frame, x, y, rule: Rule) -> #(Frame, Int) {
  let t = tones(frame.design)
  let label = " " <> string.uppercase(model.rule_name(rule)) <> " "
  let frame =
    ui.text(
      frame,
      x,
      y,
      label,
      ink(t.on_rule) |> on(rule_color(t, rule)) |> ui.bold,
    )
  #(frame, ui.len(label))
}

/// Three buttons, one for each rule, the current one filled.
pub fn switch(
  frame: Frame,
  x,
  y,
  label: String,
  current: Rule,
  wide: Int,
) -> Frame {
  let d = frame.design
  let t = tones(d)
  let can_deny = list.contains(model.fallible, label)
  list.index_fold([Pass, Mock, Deny], frame, fn(frame, rule, i) {
    let sx = x + i * { wide + 1 }
    let name = string.uppercase(model.rule_name(rule))
    case rule == current, rule == Deny && !can_deny {
      _, True ->
        frame
        |> ui.fill(sx, y, wide, 1, d.field)
        |> ui.centred(sx, wide, y, "—", ink(canvas.mix(d.muted, d.field, 0.5)))
      True, _ ->
        frame
        |> ui.fill(sx, y, wide, 1, rule_color(t, rule))
        |> ui.centred(sx, wide, y, name, ink(t.on_rule) |> ui.bold)
      False, _ ->
        frame
        |> ui.fill(sx, y, wide, 1, d.field)
        |> ui.centred(sx, wide, y, name, ink(d.muted))
        |> ui.hot(sx, y, wide, 1, model.SetRule(label, rule))
    }
  })
}

pub fn eyebrow(frame: Frame, x, y, lead: String, rest: String) -> Frame {
  let d = frame.design
  frame
  |> ui.text(x, y, lead, ink(d.accent) |> ui.bold)
  |> ui.text(x + ui.len(lead) + 2, y, rest, ink(d.muted))
}

pub fn label(frame: Frame, x, y, text: String) -> Frame {
  ui.text(frame, x, y, text, ink(frame.design.muted) |> ui.bold)
}

pub fn headline(frame: Frame, x, y, size) -> #(Frame, Int) {
  let d = frame.design
  let line_h = ui.letters_height(size) + 1
  let frame =
    list.index_fold(d.headline, frame, fn(frame, line, i) {
      ui.letters(frame, x, y + i * line_h, line, size, d.headline_fill).0
    })
  #(frame, y + list.length(d.headline) * line_h)
}

/// The cell of a point of a picture drawn into a rectangle.
pub fn to_cell(
  view: canvas.View,
  x,
  y,
  w,
  h,
  px: Float,
  py: Float,
) -> #(Int, Int) {
  let cx = { px -. view.x } /. view.w *. int.to_float(w)
  let cy = { py -. view.y } /. view.h *. int.to_float(h)
  #(x + float.round(cx), y + float.round(cy))
}

/// Type variables are numbered by the checker, letters read better. Long types are put on one line.
pub fn pretty(type_: String) -> String {
  let type_ =
    string.split(type_, "\n")
    |> list.map(string.trim)
    |> string.join(" ")
    |> string.replace("{ ", "{")
    |> string.replace(", }", "}")
    |> string.replace("[ ", "[")
    |> string.replace(" ]", "]")
    |> string.replace("( ", "(")
    |> string.replace(" )", ")")
  let chars = string.to_graphemes(type_)
  let #(out, digits, names, _) =
    list.fold(chars, #("", "", dict.new(), ""), fn(acc, c) {
      let #(out, digits, names, previous) = acc
      case is_digit(c), digits {
        True, _ ->
          case digits == "" && is_word(previous) {
            True -> #(out <> c, digits, names, c)
            False -> #(out, digits <> c, names, c)
          }
        False, "" -> #(out <> c, "", names, c)
        False, _ -> {
          let #(name, names) = letter(digits, names)
          #(out <> name <> c, "", names, c)
        }
      }
    })
  case digits {
    "" -> out
    _ -> out <> letter(digits, names).0
  }
}

fn letter(digits, names) {
  case dict.get(names, digits) {
    Ok(name) -> #(name, names)
    Error(Nil) -> {
      let name =
        string.slice("abcdefghijklmnopqrstuvwxyz", dict.size(names) % 26, 1)
      #(name, dict.insert(names, digits, name))
    }
  }
}

fn is_digit(c) {
  string.contains("0123456789", c) && c != ""
}

fn is_word(c) {
  c != ""
  && string.contains("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_", c)
}

// --- Code -------------------------------------------------------------------

/// Colours for the parts of EYG code.
fn code_inks(d: Design) {
  let t = tones(d)
  #(
    ink(d.ink),
    ink(d.ink) |> ui.bold,
    ink(d.accent) |> ui.bold,
    ink(nth(t.bright, 3) |> canvas.shade(0.25)),
    ink(nth(t.bright, 2) |> canvas.shade(0.3)),
    ink(canvas.mix(d.muted, d.page, 0.15)),
  )
}

/// Split a line of code into runs of text and their ink.
fn highlight(line: String, d: Design) -> List(#(String, ui.Ink)) {
  let #(plain, keyword, effect, text, builtin, comment) = code_inks(d)
  let chars = string.to_graphemes(line)
  scan(chars, [], plain, keyword, effect, text, builtin, comment)
  |> list.reverse
}

fn scan(chars, acc, plain, keyword, effect, text, builtin, comment) {
  let go = fn(rest, piece, ink) {
    scan(
      rest,
      [#(piece, ink), ..acc],
      plain,
      keyword,
      effect,
      text,
      builtin,
      comment,
    )
  }
  case chars {
    [] -> acc
    ["/", "/", ..rest] -> [#("//" <> string.concat(rest), comment), ..acc]
    ["\"", ..rest] -> {
      let #(inside, rest) = take_string(rest, "")
      go(rest, "\"" <> inside, text)
    }
    ["!", ..rest] -> {
      let #(word, rest) = take_word(rest, "")
      go(rest, "!" <> word, builtin)
    }
    [c, ..rest] ->
      case is_word(c) {
        True -> {
          let #(word, rest) = take_word(rest, c)
          case word {
            "let" | "match" | "handle" -> go(rest, word, keyword)
            "perform" -> {
              let #(space, rest) = take_spaces(rest, "")
              let #(name, rest) = take_word(rest, "")
              go(rest, word <> space <> name, effect)
            }
            _ -> go(rest, word, plain)
          }
        }
        False -> go(rest, c, plain)
      }
  }
}

fn take_string(chars, acc) {
  case chars {
    [] -> #(acc, [])
    ["\\", c, ..rest] -> take_string(rest, acc <> "\\" <> c)
    ["\"", ..rest] -> #(acc <> "\"", rest)
    [c, ..rest] -> take_string(rest, acc <> c)
  }
}

fn take_word(chars, acc) {
  case chars {
    [c, ..rest] ->
      case is_word(c) || is_digit(c) {
        True -> take_word(rest, acc <> c)
        False -> #(acc, chars)
      }
    [] -> #(acc, [])
  }
}

fn take_spaces(chars, acc) {
  case chars {
    [" ", ..rest] -> take_spaces(rest, acc <> " ")
    _ -> #(acc, chars)
  }
}

/// Code with line numbers on a field coloured block.
pub fn code(
  frame: Frame,
  x,
  y,
  w,
  h,
  source: String,
  cursor: Bool,
  bg: Rgb,
) -> Frame {
  let d = frame.design
  let lines = string.split(source, "\n")
  let frame = ui.fill(frame, x, y, w, h, bg)
  let number = ink(canvas.mix(d.muted, bg, 0.4)) |> on(bg)
  let last = list.length(lines) - 1
  list.index_fold(lines, frame, fn(frame, line, i) {
    case i < h - 2 {
      False -> frame
      True -> {
        let row = y + 1 + i
        let n = string.pad_start(int.to_string(i + 1), 2, " ")
        let frame = ui.text(frame, x + 1, row, n, number)
        let #(frame, end) =
          list.fold(highlight(line, d), #(frame, x + 5), fn(acc, run) {
            let #(frame, cx) = acc
            let room = x + w - 1 - cx
            case room > 0 {
              False -> #(frame, cx)
              True -> {
                let piece = string.slice(run.0, 0, room)
                #(ui.text(frame, cx, row, piece, run.1), cx + ui.len(piece))
              }
            }
          })
        case cursor && i == last {
          True -> ui.text(frame, end, row, " ", ink(d.ink) |> on(d.accent))
          False -> frame
        }
      }
    }
  })
}

// --- Pages ------------------------------------------------------------------

pub fn home(frame: Frame, x, y, w, h, model: Model) -> Frame {
  case frame.design.login {
    design.Clipboard -> greenhouse_home(frame, x, y, w, h, model)
    _ -> frame
  }
}

pub fn page(frame: Frame, x, y, w, h, model: Model) -> Frame {
  case model.page {
    model.Inspect -> inspect_page(frame, x, y, w, h, model)
    _ -> frame
  }
}

/// What a key does on a page, before it is used to move between pages.
pub fn key(model: Model, key: String) -> option.Option(model.Action) {
  case model.page, key {
    model.Inspect, "e" -> Some(model.Focus(model.Program))
    model.Inspect, "r" -> Some(model.Try)
    model.Inspect, "1" -> Some(model.Example(0))
    model.Inspect, "2" -> Some(model.Example(1))
    model.Inspect, "3" -> Some(model.Example(2))
    model.Inspect, "4" -> Some(model.Example(3))
    _, _ -> None
  }
}

/// Keys a page adds to the hints.
pub fn page_keys(page: model.Page) -> List(#(String, String)) {
  case page {
    model.Inspect -> [#("e", "edit"), #("1-4", "examples"), #("r", "run")]
    _ -> []
  }
}

// --- Greenhouse ---------------------------------------------------------------

/// What a program will do, with the rule for each effect.
/// Each effect takes `rows` rows: its name and switch, what it takes and gives back, and what the rule means.
pub fn checklist(
  frame: Frame,
  x,
  y,
  w,
  model: Model,
  rows: Int,
  most: Int,
) -> Frame {
  let d = frame.design
  let t = tones(d)
  case inspect.inspect(model.program) {
    Error(reason) ->
      ui.text(frame, x, y, forms.ellipsis(reason, w), ink(t.deny) |> ui.bold)
    Ok(report) ->
      case report.effects {
        [] ->
          frame
          |> ui.text(x, y, "✓ Pure", ink(t.pass) |> ui.bold)
          |> ui.text(
            x,
            y + 1,
            "It cannot touch the world, it only computes a value.",
            ink(d.muted),
          )
        effects ->
          list.index_fold(effects, frame, fn(frame, effect, i) {
            case i < most {
              False -> frame
              True -> {
                let row = y + i * rows
                let rule = model.rule_of(model, effect.label)
                let frame =
                  frame
                  |> ui.text(x, row, effect.label, ink(d.ink) |> ui.bold)
                  |> ui.text(
                    x,
                    row + 1,
                    forms.ellipsis(
                      pretty(effect.lift) <> "  →  " <> pretty(effect.lower),
                      w - 26,
                    ),
                    ink(d.muted),
                  )
                let frame = case rows > 2 {
                  True ->
                    ui.text(
                      frame,
                      x,
                      row + 2,
                      forms.ellipsis(meaning(effect.label, rule), w),
                      ink(rule_color(t, rule)),
                    )
                  False -> frame
                }
                let frame = case effect.known {
                  True -> frame
                  False ->
                    ui.text(
                      frame,
                      x + ui.len(effect.label) + 2,
                      row,
                      "not on the command line",
                      ink(t.deny),
                    )
                }
                switch(frame, x + w - 23, row, effect.label, rule, 7)
              }
            }
          })
      }
  }
}

/// The rules as an overlay policy, a record with a function for each effect.
pub fn policy_code(model: Model, labels: List(String)) -> String {
  let fields =
    list.map(labels, fn(label) {
      let body = case model.rule_of(model, label) {
        Pass -> "(value) -> { Pass(value) }"
        Mock ->
          "(_) -> { Mock("
          <> gate.line(gate.reply(label, gate.empty(), Mock, 0))
          <> ") }"
        Deny ->
          "(_) -> { Mock("
          <> gate.line(gate.reply(label, gate.empty(), Deny, 0))
          <> ") }"
      }
      "  " <> snake(label) <> ": " <> body <> ","
    })
  "{\n" <> string.join(fields, "\n") <> "\n  ..policy.deny_all\n}"
}

/// `ReadFile` as `read_file`.
pub fn snake(label: String) -> String {
  string.to_graphemes(label)
  |> list.index_map(fn(c, i) {
    case string.lowercase(c) == c, i {
      True, _ -> c
      False, 0 -> string.lowercase(c)
      False, _ -> "_" <> string.lowercase(c)
    }
  })
  |> string.concat
}

/// What a rule does to an effect, in words.
pub fn meaning(label: String, rule: Rule) -> String {
  let reply = gate.line(gate.reply(label, gate.empty(), rule, 0))
  case rule {
    Pass -> "Passes. It happens and the program gets the real reply."
    Mock -> "Mocked. Nothing happens, the program is given " <> reply <> "."
    Deny -> "Denied. The program is given " <> reply <> " and carries on."
  }
}

fn greenhouse_home(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = tones(d)
  let left = x + 6
  let frame =
    eyebrow(frame, left, y + 5, "EYG CLOUD", "durable compute that asks first")
  let #(frame, below) = headline(frame, left, y + 7, 2)
  let frame = ui.text(frame, left, below + 1, d.tagline, ink(d.ink) |> ui.bold)
  let #(frame, used) =
    ui.paragraph(
      frame,
      left,
      below + 3,
      100,
      "EYG infers every effect a program can perform. In EYG cloud nothing runs until you have seen that list, and every effect waits at a gate you control.",
      ink(d.muted),
    )
  // The checklist for an example program
  let card_y = below + 4 + used
  let card_w = 104
  let card_h =
    7
    + 2
    * case inspect.inspect(model.program) {
      Ok(report) -> int.min(4, list.length(report.effects))
      Error(_) -> 1
    }
  let frame = ui.card(frame, left, card_y, card_w, card_h)
  let frame =
    frame
    |> ui.text(left + 3, card_y + 1, "notes.eyg", ink(d.ink) |> ui.bold)
    |> ui.text(left + 14, card_y + 1, "checked before it runs", ink(d.muted))
    |> ui.divider(left, card_y + 2, card_w)
  let n = case inspect.inspect(model.program) {
    Ok(report) -> int.min(4, list.length(report.effects))
    Error(_) -> 1
  }
  let frame = checklist(frame, left + 3, card_y + 3, card_w - 6, model, 2, 4)
  let trace = gate.run(model.program, model.rule_of(model, _))
  let after = card_y + 4 + n * 2
  let frame = case model.tried {
    False ->
      frame
      |> ui.button(
        left + 3,
        after,
        "Run it under these rules ▸",
        Primary,
        False,
        model.Try,
      )
      |> fn(r) { r.0 }
      |> ui.text(left + 36, after, "click a rule to change it", ink(d.muted))
    True -> outcome(frame, left + 3, after, card_w - 6, trace)
  }
  // The three promises
  let promises = [
    #("Predictable", "Effects are known before it runs"),
    #("Useful", "Boxes, terminals, schedules"),
    #("Confident", "Every revision type checks"),
  ]
  let py = card_y + card_h + 3
  let frame =
    list.index_fold(promises, frame, fn(frame, promise, i) {
      let px = left + i * 37
      frame
      |> ui.text(px, py, "■", ink(nth(t.bright, i)))
      |> ui.text(px + 2, py, promise.0, ink(d.ink) |> ui.bold)
      |> ui.text(px + 2, py + 1, promise.1, ink(d.muted))
    })
  // Penelopea, holding the form
  let art_x = x + 124
  let art_w = x + w - art_x - 2
  let view = canvas.contain(pea.view(), art_w, h - 1)
  let frame =
    ui.picture(frame, art_x, y + 1, art_w, h - 1, pea.penelopea(d.line), view)
  let #(px, py, pw, ph) = pea.paper
  let #(cx, cy) =
    to_cell(view, art_x, y + 1, art_w, { h - 1 } * 2, px, py *. 1.0)
  let #(cx2, cy2) =
    to_cell(view, art_x, y + 1, art_w, { h - 1 } * 2, px +. pw, py +. ph)
  let top = y + 1 + { cy - y - 1 } / 2 + 1
  let bottom = y + 1 + { cy2 - y - 1 } / 2
  let fx = cx + 3
  let fw = cx2 - cx - 6
  let frame = case model.user, model.mode {
    None, model.SignIn ->
      ui.text(
        frame,
        fx,
        top,
        "Sign in to your cloud",
        ink(hex(pea.outline)) |> ui.bold,
      )
    None, model.SignUp ->
      ui.text(frame, fx, top, "Start growing", ink(hex(pea.outline)) |> ui.bold)
    Some(_), _ -> frame
  }
  let frame = forms.auth(frame, fx, top + 2, fw, model)
  let _ = bottom
  let _ = h
  frame
}

pub fn outcome(frame: Frame, x, y, w, trace: gate.Trace) -> Frame {
  let d = frame.design
  let t = tones(d)
  let #(word, text, color) = case trace.outcome {
    gate.Returned(value) -> #("returned", value, t.pass)
    gate.Stopped(reason) -> #("stopped", reason, t.deny)
    gate.Unparsed(reason) -> #("cannot run", reason, t.deny)
  }
  let frame =
    frame
    |> ui.text(x, y, "✓ ran", ink(color) |> ui.bold)
    |> ui.text(x + 7, y, word, ink(d.muted))
    |> ui.text(
      x + 8 + ui.len(word),
      y,
      forms.ellipsis(text, w - 10 - ui.len(word)),
      ink(d.ink) |> ui.bold,
    )
  let said = case trace.printed {
    [] -> "printed nothing"
    lines -> "printed \"" <> string.join(lines, " ") <> "\""
  }
  let counts =
    list.map([Pass, Mock, Deny], fn(rule) {
      list.count(trace.steps, fn(s) { s.rule == rule })
    })
  let summary = case counts {
    [p, m, n] ->
      int.to_string(p)
      <> " passed · "
      <> int.to_string(m)
      <> " mocked · "
      <> int.to_string(n)
      <> " denied"
    _ -> ""
  }
  frame
  |> ui.text(
    x + 7,
    y + 1,
    forms.ellipsis(summary <> " · " <> said, w - 7),
    ink(d.muted),
  )
  |> ui.button(x + w - 12, y, "Run again", Quiet, False, model.Try)
  |> fn(r) { r.0 }
}

fn inspect_page(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = tones(d)
  let left = x + 4
  let frame =
    ui.letters(frame, left, y + 2, "INSPECT", 1, d.headline_fill).0
    |> ui.text(
      left + 44,
      y + 3,
      "Type a program. Penelopea reads it and lists everything it can do, before anything happens.",
      ink(d.muted),
    )
  // Examples
  let top = y + 7
  let frame = label(frame, left, top, "EXAMPLES")
  let frame =
    list.index_fold(model.example_programs, #(frame, left + 11), fn(acc, ex, i) {
      let #(frame, ex_x) = acc
      let current = ex.1 == model.program
      let text = int.to_string(i + 1) <> " " <> ex.0
      let k = case current {
        True -> Primary
        False -> Secondary
      }
      let #(frame, bw) =
        ui.button(frame, ex_x, top, text, k, False, model.Example(i))
      #(frame, ex_x + bw + 1)
    }).0
  // The program
  let cw = 120
  let ch = 16
  let editing = model.focus == Some(model.Program)
  let frame =
    frame
    |> label(left, top + 2, "PROGRAM")
    |> ui.text(
      left + 9,
      top + 2,
      case editing {
        True -> "editing, esc when done"
        False -> "click or press e to edit"
      },
      ink(case editing {
        True -> d.accent
        False -> d.muted
      }),
    )
  let frame =
    code(frame, left, top + 3, cw, ch, model.program, editing, d.panel)
    |> ui.hot(left, top + 3, cw, ch, model.Focus(model.Program))
  let frame = case editing {
    True -> ui.text(frame, left, top + 3, "▎", ink(d.accent))
    False -> frame
  }
  let below = top + 3 + ch + 1
  // The type
  let report = inspect.inspect(model.program)
  let frame = case report {
    Ok(report) ->
      frame
      |> label(left, below, "RETURNS")
      |> ui.text(
        left + 11,
        below,
        forms.ellipsis(pretty(report.type_), cw - 12),
        ink(d.ink) |> ui.bold,
      )
      |> fn(frame) {
        case report.problems {
          [] -> frame
          [problem, ..] ->
            ui.text(
              frame,
              left + 11,
              below + 1,
              "✕ " <> forms.ellipsis(problem, cw - 14),
              ink(t.deny) |> ui.bold,
            )
        }
      }
    Error(reason) ->
      ui.text(
        frame,
        left,
        below,
        "✕ " <> forms.ellipsis(reason, cw - 2),
        ink(t.deny) |> ui.bold,
      )
  }
  // Its reference
  let frame = case reference.of(model.program) {
    Ok(cid) ->
      frame
      |> label(left, below + 2, "REFERENCE")
      |> ui.text(left + 11, below + 2, "#" <> cid, ink(d.ink))
      |> ui.text(
        left + 11,
        below + 3,
        "The same code always has this reference. Change one character and it gets a new one.",
        ink(d.muted),
      )
    Error(Nil) -> frame
  }
  // The run
  let ry = below + 5
  let frame = ui.rule(frame, left, ry, cw, d.line)
  let trace = gate.run(model.program, model.rule_of(model, _))
  let frame = case model.tried {
    False ->
      frame
      |> label(left, ry + 2, "RUN")
      |> ui.text(
        left + 11,
        ry + 2,
        "Nothing has run yet. When it does, every effect stops at its gate first.",
        ink(d.muted),
      )
      |> fn(frame) {
        ui.button(
          frame,
          left + 11,
          ry + 4,
          "Run under these rules ▸",
          Primary,
          False,
          model.Try,
        ).0
      }
    True -> {
      let frame = label(frame, left, ry + 2, "RUN, STEP BY STEP")
      let shown = int.min(6, list.length(trace.steps))
      let frame =
        list.index_fold(trace.steps, frame, fn(frame, step, i) {
          case i < shown {
            False -> frame
            True -> {
              let row = ry + 4 + i
              let #(frame, pw) = pill(frame, left, row, step.rule)
              frame
              |> ui.text(
                left + 8,
                row,
                forms.ellipsis(step.label <> "(" <> step.argument <> ")", 56),
                ink(d.ink),
              )
              |> ui.text(
                left + 66,
                row,
                forms.ellipsis("→ " <> step.reply, cw - 66),
                ink(d.muted),
              )
              |> fn(frame) {
                let _ = pw
                frame
              }
            }
          }
        })
      let frame = case trace.steps {
        [] ->
          ui.text(
            frame,
            left,
            ry + 4,
            "No effects, nothing to stop.",
            ink(d.muted),
          )
        _ -> frame
      }
      outcome(frame, left, ry + 5 + int.max(shown, 1), cw, trace)
    }
  }
  // The checklist
  let rx = left + cw + 5
  let rw = x + w - rx - 3
  let ry = top
  let rh = y + h - ry - 1
  let frame = ui.card(frame, rx, ry, rw, rh)
  let pw = 26
  let frame =
    ui.picture(
      frame,
      rx + rw - pw - 2,
      ry + 1,
      pw,
      13,
      pea.plain(d.panel),
      canvas.contain(pea.view(), pw, 13),
    )
  let count = case report {
    Ok(r) -> list.length(r.effects)
    Error(_) -> 0
  }
  let said = case report, count {
    Error(_), _ -> "I can't read this yet."
    _, 0 -> "Nothing to check. It's pure."
    _, 1 -> "It can do one thing."
    _, n -> "It can do " <> int.to_string(n) <> " things."
  }
  let frame =
    frame
    |> label(rx + 3, ry + 2, "PENELOPEA'S CHECKLIST")
    |> ui.text(rx + 3, ry + 4, said, ink(d.ink) |> ui.bold)
    |> ui.text(
      rx + 3,
      ry + 6,
      "Found by type inference, without running it.",
      ink(d.muted),
    )
    |> ui.text(
      rx + 3,
      ry + 7,
      "You decide what each one is allowed to do.",
      ink(d.muted),
    )
    |> ui.divider(rx, ry + 14, rw)
  let frame = checklist(frame, rx + 3, ry + 16, rw - 6, model, 4, 8)
  // The rules are a program too
  case report {
    Ok(inspect.Report(effects: [_, ..] as effects, ..)) -> {
      let n = list.length(effects)
      let py = ry + 16 + n * 4
      let source = policy_code(model, list.map(effects, fn(e) { e.label }))
      let lines = list.length(string.split(source, "\n"))
      let frame =
        frame
        |> ui.divider(rx, py, rw)
        |> label(rx + 3, py + 2, "YOUR RULES ARE A PROGRAM TOO")
        |> ui.text(
          rx + 33,
          py + 2,
          "the gate runs this policy, nothing else",
          ink(d.muted),
        )
        |> code(rx + 3, py + 4, rw - 6, lines + 2, source, False, d.page)
      case reference.of(source) {
        Ok(cid) ->
          ui.text(
            frame,
            rx + 3,
            py + 7 + lines,
            forms.ellipsis("pinned as #" <> cid, rw - 6),
            ink(d.muted),
          )
        Error(Nil) -> frame
      }
    }
    _ -> frame
  }
}
