//// Permission Slip: agents ask, people sign.
////
//// An agent can only act by running EYG code, so a request to act is a program.
//// The slip shows that program and every effect type inference finds in it, and nothing runs until it is signed.

import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import showcase/agency
import showcase/canvas.{type Rgb}
import showcase/forms
import showcase/gate
import showcase/inspect
import showcase/model.{
  type Decision, type Model, Always, Deny, Mock, Mocked, Once, Refused,
}
import showcase/reference
import showcase/ui.{type Frame, Primary, Secondary, ink, on}

/// A program an agent has asked to run.
pub type Request {
  Request(agent: String, file: String, asked: String, why: String, code: String)
}

pub fn requests() -> List(Request) {
  [
    Request(
      "tidy-bot",
      "notes.eyg",
      "9 minutes ago",
      "Archive today's notes",
      example("notes"),
    ),
    Request(
      "scribe",
      "standup.eyg",
      "2 minutes ago",
      "Post the standup and log it",
      "let now = perform Now({})
let entry = !string_to_binary(\"- standup sent\\n\")
let _ = perform AppendFile({path: \"log/standup.md\", contents: entry})
let _ = perform StandardOut(\"standup posted\")
now",
    ),
    Request(
      "deploy-bot",
      "token.eyg",
      "14 minutes ago",
      "Check the GitHub token is set",
      example("token"),
    ),
    Request(
      "janitor",
      "cleanup.eyg",
      "1 hour ago",
      "Clear the build cache",
      "let files = perform ReadDirectory(\"tmp\")
let _ = perform DeleteFile(\"tmp/cache.bin\")
files",
    ),
    Request(
      "forecast",
      "weather.eyg",
      "3 hours ago",
      "Fetch today's weather",
      "let request = {
  method: GET({}), scheme: HTTPS({}), host: \"api.weather.dev\",
  port: None({}), path: \"/today\", query: None({}),
  headers: [], body: !string_to_binary(\"\")
}
match perform Fetch(request) {
  Ok(response) -> { response.status }
  Error(_) -> { 0 }
}",
    ),
  ]
}

fn example(name) {
  case list.key_find(model.example_programs, name) {
    Ok(code) -> code
    Error(Nil) -> ""
  }
}

fn request(i: Int) -> Request {
  let all = requests()
  case list.drop(all, i % list.length(all)) {
    [r, ..] -> r
    [] -> Request("", "", "", "", "")
  }
}

// --- Stamps -----------------------------------------------------------------

pub fn decision_name(decision: Decision) -> String {
  case decision {
    Once -> "ALLOWED ONCE"
    Always -> "ALWAYS ALLOWED"
    Mocked -> "MOCKED"
    Refused -> "REFUSED"
  }
}

fn decision_color(frame: Frame, decision: Decision) -> Rgb {
  let t = agency.tones(frame.design)
  case decision {
    Once | Always -> t.pass
    Mocked -> t.mock
    Refused -> t.deny
  }
}

/// A decision as a stamp, returning its width.
fn stamp(frame: Frame, x, y, decision: Decision) -> #(Frame, Int) {
  let color = decision_color(frame, decision)
  let mark = case decision {
    Refused -> "✕ "
    Mocked -> "~ "
    _ -> "✓ "
  }
  let text = " " <> mark <> decision_name(decision) <> " "
  #(
    ui.text(
      frame,
      x,
      y,
      text,
      ink(color) |> on(canvas.tint(color, 0.88)) |> ui.bold,
    ),
    ui.len(text),
  )
}

/// The rule a decision gives an effect, or none when nothing runs.
fn decided_rule(model: Model, decision: Decision, label: String) {
  case decision {
    Once | Always -> Some(model.rule_of(model, label))
    Mocked -> Some(Mock)
    Refused -> None
  }
}

// --- Home -------------------------------------------------------------------

pub fn home(frame: Frame, x, y, _w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 6
  let top = y + 6
  let frame =
    agency.eyebrow(frame, left, top, "EYG CLOUD", "agents ask, people sign")
  // The second line is marked with a highlighter, it is the promise.
  let line_h = ui.letters_height(2) + 1
  let frame = case d.headline {
    [first, second] -> {
      let wide = canvas.text_width(second) * 2
      frame
      |> ui.letters(left, top + 2, first, 2, [d.ink])
      |> fn(r) { r.0 }
      |> ui.fill(left - 2, top + 2 + line_h + 3, wide + 5, 4, d.accent2)
      |> ui.letters(left, top + 2 + line_h, second, 2, [d.accent])
      |> fn(r) { r.0 }
    }
    _ -> agency.headline(frame, left, top + 2, 2).0
  }
  let below = top + 2 + 2 * line_h
  let frame = ui.text(frame, left, below + 1, d.tagline, ink(d.ink) |> ui.bold)
  let #(frame, used) =
    ui.paragraph(
      frame,
      left,
      below + 2,
      104,
      "An agent has no shell, no secrets and no side doors. To do anything it sends you a slip: the code, and every effect in it.",
      ink(d.muted),
    )
  // How a slip works
  let sy = below + 4 + used
  let steps = [
    #(
      "An agent writes EYG code",
      "It can only act through effects, so the code is the whole request.",
    ),
    #(
      "Penelopea lists every effect",
      "Found by type inference, before a single line runs.",
    ),
    #(
      "You sign, then it runs",
      "Allow once, always, mock it or refuse. Each decision is recorded.",
    ),
  ]
  let frame =
    list.index_fold(steps, frame, fn(frame, step, i) {
      let row = sy + i * 4
      frame
      |> ui.fill(left, row, 5, 3, agency.nth(t.soft, i))
      |> ui.centred(
        left,
        5,
        row + 1,
        int.to_string(i + 1),
        ink(agency.nth(t.bright, i)) |> ui.bold,
      )
      |> ui.text(left + 7, row, step.0, ink(d.ink) |> ui.bold)
      |> ui.text(left + 7, row + 1, step.1, ink(d.muted))
    })
  let promise = " Nothing an agent does goes unsigned. "
  let frame =
    ui.text(
      frame,
      left,
      sy + 13,
      promise,
      ink(d.ink) |> on(d.accent2) |> ui.bold,
    )
    |> ui.text(
      left + ui.len(promise) + 2,
      sy + 13,
      "Not one effect, not ever.",
      ink(d.muted),
    )
  // The slip
  slip(frame, x + 124, y + 2, 104, h - 4, model, 0)
}

/// A slip for a request, with older slips peeking out behind it.
fn slip(frame: Frame, rx, top, rw, room, model: Model, i: Int) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let r = request(i)
  let lines = list.length(string.split(r.code, "\n"))
  let count = case inspect.inspect(r.code) {
    Ok(report) -> list.length(report.effects)
    Error(_) -> 0
  }
  let signing = case model.user {
    None -> forms.auth_height(model) + 5
    Some(_) -> 12
  }
  let sh = int.min(room, 14 + lines + 2 * int.min(count, 4) + signing)
  let top = top + { room - sh } / 2
  // Older slips, already stamped
  let frame =
    frame
    |> ui.card(rx + 6, top + 2, rw, sh - 4)
    |> ui.fill(rx + rw + 3, top + 8, 2, 3, t.mock)
    |> ui.card(rx + 3, top + 1, rw, sh - 2)
    |> ui.fill(rx + rw, top + 4, 2, 3, t.pass)
    |> ui.card(rx, top, rw, sh)
  let ix = rx + 3
  let iw = rw - 6
  let frame =
    frame
    |> ui.text(ix, top + 1, "PERMISSION SLIP", ink(d.accent) |> ui.bold)
    |> ui.text(rx + rw - 10, top + 1, "№ 0042", ink(d.muted))
    |> ui.divider(rx, top + 2, rw)
    |> ui.text(ix, top + 4, "From", ink(d.muted))
    |> ui.text(ix + 7, top + 4, r.agent, ink(d.ink) |> ui.bold)
    |> ui.text(
      ix + 8 + ui.len(r.agent),
      top + 4,
      "an agent · asked " <> r.asked,
      ink(d.muted),
    )
    |> ui.text(ix, top + 5, "Wants", ink(d.muted))
    |> ui.text(ix + 7, top + 5, r.why, ink(d.ink) |> ui.bold)
  // The code
  let frame =
    frame
    |> agency.label(ix, top + 7, "THE CODE, IN FULL")
    |> ui.text(
      ix + 19,
      top + 7,
      r.file
        <> case reference.of(r.code) {
        Ok(cid) -> "  #" <> string.slice(cid, 0, 24) <> "…"
        Error(Nil) -> ""
      },
      ink(d.muted),
    )
    |> agency.code(ix, top + 8, iw, lines + 2, r.code, False, d.field)
  // The effects
  let ey = top + 11 + lines
  let asking = model.Model(..model, program: r.code)
  let frame =
    frame
    |> agency.label(ix, ey, "IT WILL")
    |> ui.text(
      ix + 8,
      ey,
      "every effect, found by type inference · choose a rule for each",
      ink(d.muted),
    )
    |> agency.checklist(ix, ey + 2, iw, asking, 2, 4)
  // Signing
  let sy = ey + 3 + 2 * int.min(count, 4)
  let frame = ui.divider(frame, rx, sy, rw)
  let decision = dict.get(model.decisions, i)
  case model.user {
    None -> {
      let frame =
        frame
        |> ui.text(ix, sy + 2, "Sign to decide", ink(d.ink) |> ui.bold)
        |> forms.auth(ix, sy + 4, 46, model)
      let sx = ix + 52
      frame
      |> ui.text(sx, sy + 2, "Your signature", ink(d.muted))
      |> ui.text(sx, sy + 6, "✕", ink(d.accent) |> ui.bold)
      |> ui.rule(sx + 2, sy + 6, iw - 54, d.ink)
      |> ui.text(
        sx,
        sy + 7,
        "Signed by the account you sign in with.",
        ink(d.muted),
      )
      |> decisions(sx, sy + 10, model, i, False, 2)
    }
    Some(#(email, _)) -> {
      let frame =
        frame
        |> ui.text(ix, sy + 2, "Signed in as", ink(d.muted))
        |> ui.text(ix + 13, sy + 2, email, ink(d.accent) |> ui.bold)
        |> ui.text(ix, sy + 4, "✕", ink(d.accent) |> ui.bold)
        |> ui.rule(ix + 2, sy + 4, 40, d.ink)
        |> ui.text(ix + 3, sy + 3, email, ink(d.accent) |> ui.bold)
      case decision {
        Ok(decision) -> {
          let #(frame, _) = stamp(frame, ix, sy + 7, decision)
          frame
          |> ui.text(
            ix,
            sy + 9,
            "Recorded on " <> r.file <> ", see Records.",
            ink(d.muted),
          )
        }
        Error(Nil) -> decisions(frame, ix, sy + 7, model, i, True, 4)
      }
    }
  }
}

/// The four decisions as buttons, numbered for keys, `across` to a row.
fn decisions(
  frame: Frame,
  x,
  y,
  model: Model,
  i: Int,
  live: Bool,
  across: Int,
) -> Frame {
  let d = frame.design
  let options = [
    #("1 Allow once", Once),
    #("  2 Always  ", Always),
    #(" 3 Mock it  ", Mocked),
    #("  4 Refuse  ", Refused),
  ]
  let wide = 16
  let _ = model
  list.index_fold(options, frame, fn(frame, option, n) {
    let bx = x + { n % across } * { wide + 1 }
    let by = y + { n / across } * 2
    let kind = case option.1 {
      Once -> Primary
      _ -> Secondary
    }
    case live {
      True ->
        ui.button(
          frame,
          bx,
          by,
          option.0,
          kind,
          False,
          model.Decide(i, option.1),
        ).0
      False ->
        frame
        |> ui.fill(bx, by, wide, 1, d.field)
        |> ui.centred(
          bx,
          wide,
          by,
          option.0,
          ink(canvas.mix(d.muted, d.field, 0.25)),
        )
    }
  })
}

// --- Approvals ----------------------------------------------------------------

pub fn approvals(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 4
  let all = requests()
  let n = list.length(all)
  let current = model.selected % n
  let waiting =
    n - list.length(list.filter(dict.keys(model.decisions), fn(i) { i < n }))
  let frame =
    ui.letters(frame, left, y + 2, "APPROVALS", 1, [d.ink]).0
    |> ui.text(
      left,
      y + 7,
      int.to_string(waiting) <> " waiting · nothing runs until you decide",
      ink(d.muted),
    )
  // The queue
  let lw = 70
  let frame =
    list.index_fold(all, frame, fn(frame, r, i) {
      let row = y + 9 + i * 5
      let chosen = i == current
      let decided = dict.get(model.decisions, i)
      let frame = case chosen {
        True -> ui.fill(frame, left, row, lw, 4, d.panel)
        False -> frame
      }
      let bar = case decided {
        Ok(decision) -> decision_color(frame, decision)
        Error(Nil) -> d.accent2
      }
      let frame =
        frame
        |> ui.fill(left, row, 1, 4, bar)
        |> ui.text(left + 3, row, r.agent, ink(d.ink) |> ui.bold)
        |> ui.text(left + 4 + ui.len(r.agent), row, r.file, ink(d.accent))
        |> ui.text(left + lw - 1 - ui.len(r.asked), row, r.asked, ink(d.muted))
        |> ui.text(left + 3, row + 1, r.why, ink(d.ink))
      let effects = case inspect.inspect(r.code) {
        Ok(report) -> list.map(report.effects, fn(e) { e.label })
        Error(_) -> []
      }
      let frame = case decided {
        Ok(decision) -> stamp(frame, left + 3, row + 2, decision).0
        Error(Nil) ->
          ui.text(
            frame,
            left + 3,
            row + 2,
            forms.ellipsis(string.join(effects, " · "), lw - 6),
            ink(d.muted),
          )
      }
      ui.hot(frame, left, row, lw, 4, model.Select(i))
    })
  // The request in full
  let rx = left + lw + 4
  let rw = x + w - rx - 3
  let r = request(current)
  let frame = ui.card(frame, rx, y + 2, rw, h - 3)
  let ix = rx + 3
  let frame =
    frame
    |> ui.text(ix, y + 3, r.agent, ink(d.ink) |> ui.bold)
    |> ui.text(ix + ui.len(r.agent) + 1, y + 3, "wants to", ink(d.muted))
    |> ui.text(ix + ui.len(r.agent) + 10, y + 3, r.why, ink(d.ink) |> ui.bold)
    |> ui.text(rx + rw - 3 - ui.len(r.asked), y + 3, r.asked, ink(d.muted))
    |> ui.divider(rx, y + 4, rw)
  let lines = list.length(string.split(r.code, "\n"))
  let iw = rw - 6
  let frame =
    frame
    |> agency.label(ix, y + 6, "THE CODE")
    |> ui.text(ix + 10, y + 6, r.file, ink(d.muted))
    |> fn(frame) {
      case reference.of(r.code) {
        Ok(cid) ->
          ui.text(
            frame,
            rx + rw - 5 - ui.len(cid),
            y + 6,
            "#" <> cid,
            ink(d.muted),
          )
        Error(Nil) -> frame
      }
    }
    |> agency.code(ix, y + 7, iw, lines + 2, r.code, False, d.field)
  // Its effects
  let ey = y + 10 + lines
  let asking = model.Model(..model, program: r.code)
  let frame =
    frame
    |> agency.label(ix, ey, "IT WILL")
    |> ui.text(
      ix + 8,
      ey,
      "found by type inference, before anything runs",
      ink(d.muted),
    )
  let count = case inspect.inspect(r.code) {
    Ok(report) -> int.min(5, list.length(report.effects))
    Error(_) -> 0
  }
  let rows = case count > 3 {
    True -> 3
    False -> 4
  }
  let frame = agency.checklist(frame, ix, ey + 2, iw, asking, rows, 5)
  // What allowing it would do
  let py = ey + 2 + count * rows
  let preview = gate.run(r.code, model.rule_of(model, _))
  let frame =
    frame
    |> agency.label(ix, py, "IF YOU ALLOW IT")
    |> ui.text(
      ix + 16,
      py,
      "a dry run under these rules, nothing real happens yet",
      ink(d.muted),
    )
  let frame =
    list.index_fold(preview.steps, frame, fn(frame, step, i) {
      case i < 5 {
        False -> frame
        True -> {
          let row = py + 2 + i
          let #(frame, _) = agency.pill(frame, ix, row, step.rule)
          frame
          |> ui.text(ix + 8, row, step.label, ink(d.ink) |> ui.bold)
          |> ui.text(
            ix + 23,
            row,
            forms.ellipsis("gives back " <> step.reply, iw - 23),
            ink(d.muted),
          )
        }
      }
    })
  let frame = case preview.outcome {
    gate.Returned(value) ->
      frame
      |> ui.text(
        ix,
        py + 3 + int.min(5, list.length(preview.steps)),
        "and returns",
        ink(d.muted),
      )
      |> ui.text(
        ix + 12,
        py + 3 + int.min(5, list.length(preview.steps)),
        forms.ellipsis(value, iw - 12),
        ink(d.ink) |> ui.bold,
      )
    _ -> frame
  }
  // The decision
  let dy = y + h - 12
  let frame = ui.divider(frame, rx, dy, rw)
  let frame = case dict.get(model.decisions, current) {
    Error(Nil) ->
      frame
      |> ui.text(ix, dy + 2, "Your decision", ink(d.ink) |> ui.bold)
      |> ui.text(
        ix + 15,
        dy + 2,
        "press 1 to 4, the agent waits until you do",
        ink(d.muted),
      )
      |> decisions(ix, dy + 4, model, current, True, 4)
    Ok(decision) -> {
      let #(frame, sw) = stamp(frame, ix, dy + 2, decision)
      let frame =
        ui.text(
          frame,
          ix + sw + 2,
          dy + 2,
          case model.user {
            Some(#(email, _)) -> "signed by " <> email
            None -> "signed on this device"
          },
          ink(d.muted),
        )
      let trace = case decision {
        Refused -> None
        _ ->
          Some(
            gate.run(r.code, fn(label) {
              case decided_rule(model, decision, label) {
                Some(rule) -> rule
                None -> Deny
              }
            }),
          )
      }
      case trace {
        None ->
          ui.text(
            frame,
            ix,
            dy + 4,
            "Nothing ran. The agent was told no and the slip is closed.",
            ink(d.ink),
          )
        Some(trace) -> agency.outcome(frame, ix, dy + 4, rw - 6, trace)
      }
    }
  }
  let _ = t
  frame
}

// --- Records ----------------------------------------------------------------

/// A signed slip in the ledger.
type Entry {
  Entry(when: String, request: Int, decision: Decision, by: String)
}

fn ledger(model: Model) -> List(Entry) {
  let me = case model.user {
    Some(#(email, _)) -> email
    None -> "you, on this device"
  }
  let today =
    dict.to_list(model.decisions)
    |> list.map(fn(pair) { Entry("just now", pair.0, pair.1, me) })
  list.append(today, [
    Entry("today 09:12", 1, Once, "ada@example.com"),
    Entry("today 08:40", 0, Always, "ada@example.com"),
    Entry("yesterday 17:05", 4, Mocked, "lin@example.com"),
    Entry("yesterday 16:51", 3, Refused, "ada@example.com"),
    Entry("yesterday 11:30", 2, Once, "sam@example.com"),
    Entry("Mon 14:02", 0, Once, "ada@example.com"),
    Entry("Mon 09:47", 3, Mocked, "lin@example.com"),
    Entry("Sun 22:15", 4, Refused, "sam@example.com"),
    Entry("Sat 10:00", 1, Always, "ada@example.com"),
  ])
}

pub fn records(frame: Frame, x, y, w, _h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 4
  let entries = ledger(model)
  let n = list.length(entries)
  let current = model.selected % n
  let frame =
    ui.letters(frame, left, y + 2, "RECORDS", 1, [d.ink]).0
    |> ui.text(
      left,
      y + 7,
      "Every slip, who signed it, and exactly what the code was given back.",
      ink(d.muted),
    )
  // Totals
  let allowed =
    list.count(entries, fn(e) { e.decision == Once || e.decision == Always })
  let mocked = list.count(entries, fn(e) { e.decision == Mocked })
  let refused = list.count(entries, fn(e) { e.decision == Refused })
  let tiles = [
    #(int.to_string(allowed), "allowed", t.pass),
    #(int.to_string(mocked), "mocked", t.mock),
    #(int.to_string(refused), "refused", t.deny),
    #("0", "ran without a signature", d.accent),
  ]
  let frame =
    list.index_fold(tiles, frame, fn(frame, tile, i) {
      let tx = left + 112 + i * 30
      frame
      |> ui.letters(tx, y + 2, tile.0, 1, [tile.2])
      |> fn(r) { r.0 }
      |> ui.text(tx, y + 7, tile.1, ink(d.muted))
    })
  // The ledger
  let ty = y + 10
  let cols = [
    #("WHEN", 0),
    #("AGENT", 18),
    #("PROGRAM", 32),
    #("REFERENCE", 47),
    #("EFFECTS", 82),
    #("DECISION", 140),
    #("SIGNED BY", 162),
  ]
  let tw = x + w - left - 4
  let frame =
    list.fold(cols, frame, fn(frame, col) {
      agency.label(frame, left + 1 + col.1, ty, col.0)
    })
    |> ui.rule(left, ty + 1, tw, d.line)
  let shown = int.min(n, 10)
  let frame =
    list.index_fold(entries, frame, fn(frame, e, i) {
      case i < shown {
        False -> frame
        True -> {
          let row = ty + 2 + i * 2
          let r = request(e.request)
          let chosen = i == current
          let frame = case chosen {
            True ->
              frame
              |> ui.fill(left, row, tw, 1, d.panel)
              |> ui.fill(left, row, 1, 1, d.accent)
            False -> frame
          }
          let effects = case inspect.inspect(r.code) {
            Ok(report) -> list.map(report.effects, fn(e) { e.label })
            Error(_) -> []
          }
          let cid = case reference.of(r.code) {
            Ok(cid) -> "#" <> string.slice(cid, 0, 30) <> "…"
            Error(Nil) -> ""
          }
          frame
          |> ui.text(left + 1, row, e.when, ink(d.muted))
          |> ui.text(left + 19, row, r.agent, ink(d.ink) |> ui.bold)
          |> ui.text(left + 33, row, r.file, ink(d.accent))
          |> ui.text(left + 48, row, cid, ink(d.muted))
          |> ui.text(
            left + 83,
            row,
            forms.ellipsis(string.join(effects, " · "), 54),
            ink(d.ink),
          )
          |> fn(frame) { stamp(frame, left + 141, row, e.decision).0 }
          |> ui.text(
            left + 163,
            row,
            forms.ellipsis(e.by, tw - 164),
            ink(d.ink),
          )
          |> ui.hot(left, row, tw, 1, model.Select(i))
        }
      }
    })
  // What the chosen run was given
  let by = ty + 3 + shown * 2
  let e = case list.drop(entries, current) {
    [e, ..] -> e
    [] -> Entry("", 0, Once, "")
  }
  let r = request(e.request)
  let lines = list.length(string.split(r.code, "\n"))
  let frame =
    frame
    |> ui.rule(left, by, tw, d.line)
    |> agency.label(left + 1, by + 2, string.uppercase(r.file))
    |> ui.text(
      left + 3 + ui.len(r.file),
      by + 2,
      "as " <> r.agent <> " asked to run it · j k to choose a row",
      ink(d.muted),
    )
    |> agency.code(left + 1, by + 4, 100, lines + 2, r.code, False, d.panel)
  let gx = left + 108
  let gw = tw - 108
  let frame =
    frame
    |> agency.label(gx, by + 2, "WHAT IT WAS GIVEN")
    |> fn(frame) { stamp(frame, gx + 19, by + 2, e.decision).0 }
    |> ui.text(gx + 40, by + 2, "signed by " <> e.by, ink(d.muted))
  case e.decision {
    Refused ->
      frame
      |> ui.text(
        gx,
        by + 4,
        "Nothing. It was refused, so it never ran.",
        ink(t.deny) |> ui.bold,
      )
      |> ui.text(
        gx,
        by + 5,
        "The agent was told no, and its code was not started.",
        ink(d.muted),
      )
    decision -> {
      let trace =
        gate.run(r.code, fn(label) {
          case decided_rule(model, decision, label) {
            Some(rule) -> rule
            None -> Deny
          }
        })
      let frame =
        list.index_fold(trace.steps, frame, fn(frame, step, i) {
          case i < 5 {
            False -> frame
            True -> {
              let row = by + 4 + i * 2
              let #(frame, _) = agency.pill(frame, gx, row, step.rule)
              frame
              |> ui.text(gx + 8, row, step.label, ink(d.ink) |> ui.bold)
              |> ui.text(
                gx + 8,
                row + 1,
                forms.ellipsis("gave back " <> step.reply, gw - 9),
                ink(d.muted),
              )
            }
          }
        })
      let oy = by + 5 + 2 * int.min(5, list.length(trace.steps))
      case trace.outcome {
        gate.Returned(value) ->
          frame
          |> ui.text(gx, oy, "✓ returned", ink(t.pass) |> ui.bold)
          |> ui.text(
            gx + 11,
            oy,
            forms.ellipsis(value, gw - 12),
            ink(d.ink) |> ui.bold,
          )
        gate.Stopped(reason) ->
          ui.text(
            frame,
            gx,
            oy,
            forms.ellipsis("stopped " <> reason, gw),
            ink(t.deny),
          )
        gate.Unparsed(_) -> frame
      }
    }
  }
}

pub fn key(model: Model, key: String) -> option.Option(model.Action) {
  let n = list.length(requests())
  case model.page, key {
    model.Approvals, "1" -> Some(model.Decide(model.selected % n, Once))
    model.Approvals, "2" -> Some(model.Decide(model.selected % n, Always))
    model.Approvals, "3" -> Some(model.Decide(model.selected % n, Mocked))
    model.Approvals, "4" -> Some(model.Decide(model.selected % n, Refused))
    _, _ -> None
  }
}

pub fn page_keys(page: model.Page) -> List(#(String, String)) {
  case page {
    model.Approvals -> [#("1-4", "decide")]
    _ -> []
  }
}
