//// Switchboard: a policy you can touch.
////
//// Every effect has a three way switch, pass, mock or deny, and the switches are also an EYG program,
//// the overlay policy that every agent, terminal and schedule is run under.

import gleam/int
import gleam/list
import gleam/string
import showcase/agency
import showcase/canvas
import showcase/forms
import showcase/gate
import showcase/inspect
import showcase/model.{type Model, type Rule, Deny, Mock, Pass}
import showcase/reference
import showcase/slip
import showcase/ui.{type Frame, ink}

/// The effects on the front panel.
const front = [
  "ReadFile", "WriteFile", "Fetch", "Env", "StandardOut", "Now", "Random",
  "DeleteFile",
]

/// Effects described in a few words.
fn about(label: String) -> String {
  case label {
    "ReadFile" -> "read a file"
    "WriteFile" -> "replace a file"
    "AppendFile" -> "add to a file"
    "DeleteFile" -> "delete a file"
    "MakeDirectory" -> "make a directory"
    "ReadDirectory" -> "list a directory"
    "Fetch" -> "call the internet"
    "Env" -> "read a secret"
    "StandardOut" -> "print a line"
    "StandardError" -> "print an error"
    "Now" -> "read the clock"
    "Random" -> "roll a number"
    "Sleep" -> "wait a while"
    "Flip" -> "toss a coin"
    _ -> ""
  }
}

/// Programs of the agents that use an effect.
fn users(label: String) -> List(String) {
  slip.requests()
  |> list.filter(fn(r) {
    case inspect.inspect(r.code) {
      Ok(report) -> list.any(report.effects, fn(e) { e.label == label })
      Error(_) -> False
    }
  })
  |> list.map(fn(r) { r.file })
}

fn reply(label: String, rule: Rule) -> String {
  gate.line(gate.reply(label, gate.empty(), rule, 0))
}

fn types() {
  inspect.command_line()
}

fn lift(label: String) -> String {
  case list.find(types(), fn(e) { e.label == label }) {
    Ok(e) -> agency.pretty(e.lift)
    Error(Nil) -> ""
  }
}

fn lower(label: String) -> String {
  case list.find(types(), fn(e) { e.label == label }) {
    Ok(e) -> agency.pretty(e.lower)
    Error(Nil) -> ""
  }
}

// --- Home -------------------------------------------------------------------

pub fn home(frame: Frame, x, y, w, _h, model: Model) -> Frame {
  let d = frame.design
  let left = x + 6
  let top = y + 3
  let frame =
    agency.eyebrow(frame, left, top, "EYG CLOUD", "one policy for every agent")
  let line_h = ui.letters_height(2) + 1
  let frame = case d.headline {
    [first, second] ->
      frame
      |> ui.letters(left, top + 2, first, 2, [d.ink])
      |> fn(r) { r.0 }
      |> ui.letters(left, top + 2 + line_h, second, 2, [d.accent])
      |> fn(r) { r.0 }
    _ -> agency.headline(frame, left, top + 2, 2).0
  }
  let below = top + 2 + 2 * line_h
  let frame =
    frame
    |> ui.text(left, below + 1, d.tagline, ink(d.ink) |> ui.bold)
    |> ui.text(
      left,
      below + 2,
      "Flip a switch and the policy below changes with it. It is EYG code, so it is checked, pinned and testable.",
      ink(d.muted),
    )
  // The front panel
  let gy = below + 5
  let mw = 35
  let mh = 11
  let frame =
    list.index_fold(front, frame, fn(frame, label, i) {
      module(
        frame,
        left + { i % 4 } * { mw + 1 },
        gy + { i / 4 } * { mh + 1 },
        mw,
        mh,
        model,
        label,
        i,
      )
    })
  // The policy, as code
  let px = left + 4 * { mw + 1 } + 3
  let pw = x + w - px - 3
  let bottom = gy + 2 * { mh + 1 } - 1
  policy_panel(frame, px, y + 2, pw, bottom - y - 2, model, front)
}

/// One effect, with its switch.
fn module(
  frame: Frame,
  x,
  y,
  w,
  h,
  model: Model,
  label: String,
  i: Int,
) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let rule = model.rule_of(model, label)
  let color = agency.rule_color(t, rule)
  let used = users(label)
  frame
  |> ui.card(x, y, w, h)
  |> ui.text(x + 2, y + 1, "●", ink(color))
  |> ui.text(x + 4, y + 1, label, ink(d.ink) |> ui.bold)
  |> ui.text(
    x + w - 4,
    y + 1,
    string.pad_start(int.to_string(i + 1), 2, "0"),
    ink(d.muted),
  )
  |> ui.text(x + 4, y + 2, about(label), ink(d.muted))
  |> agency.switch(x + 2, y + 4, label, rule, 9)
  |> ui.text(x + 2, y + 6, "gives back", ink(d.muted))
  |> ui.text(
    x + 2,
    y + 7,
    forms.ellipsis(reply(label, rule), w - 4),
    ink(d.ink),
  )
  |> ui.text(
    x + 2,
    y + 9,
    forms.ellipsis(
      case used {
        [] -> "no agent uses it yet"
        files -> "in " <> string.join(files, ", ")
      },
      w - 4,
    ),
    ink(canvas.mix(d.muted, d.panel, 0.2)),
  )
}

/// The rules as an overlay policy, with its reference and the examples run under it.
fn policy_panel(frame: Frame, x, y, w, h, model: Model, labels) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let source = agency.policy_code(model, labels)
  let lines = list.length(string.split(source, "\n"))
  let frame =
    frame
    |> ui.card(x, y, w, h)
    |> ui.text(x + 3, y + 1, "policy.eyg", ink(d.ink) |> ui.bold)
    |> ui.text(x + 15, y + 1, "kept in step with the switches", ink(d.muted))
    |> ui.divider(x, y + 2, w)
    |> agency.code(x + 2, y + 3, w - 4, lines + 2, source, False, d.field)
  let ry = y + 5 + lines
  let frame = case reference.of(source) {
    Ok(cid) ->
      frame
      |> agency.label(x + 3, ry, "PINNED AS")
      |> ui.text(x + 3, ry + 1, forms.ellipsis("#" <> cid, w - 6), ink(d.ink))
    Error(Nil) -> frame
  }
  let ty = ry + 3
  let frame =
    frame
    |> ui.divider(x, ty, w)
    |> agency.label(x + 3, ty + 2, "TESTED AGAINST EVERY AGENT")
  let all = slip.requests()
  list.index_fold(all, frame, fn(frame, r, i) {
    let row = ty + 4 + i * 3
    case row < y + h - 2 {
      False -> frame
      True -> {
        let trace = gate.run(r.code, model.rule_of(model, _))
        let #(mark, color, said) = case trace.outcome {
          gate.Returned(value) -> #("✓", t.pass, value)
          gate.Stopped(reason) -> #("✕", t.deny, reason)
          gate.Unparsed(reason) -> #("✕", t.deny, reason)
        }
        let counts =
          list.map([Pass, Mock, Deny], fn(rule) {
            list.count(trace.steps, fn(s) { s.rule == rule })
          })
        let tally = case counts {
          [p, m, n] ->
            int.to_string(p)
            <> " pass "
            <> int.to_string(m)
            <> " mock "
            <> int.to_string(n)
            <> " deny"
          _ -> ""
        }
        frame
        |> ui.text(x + 3, row, mark, ink(color) |> ui.bold)
        |> ui.text(x + 5, row, r.file, ink(d.ink) |> ui.bold)
        |> ui.text(x + 19, row, tally, ink(d.muted))
        |> ui.text(
          x + 5,
          row + 1,
          forms.ellipsis("returns " <> said, w - 8),
          ink(d.muted),
        )
      }
    }
  })
}

// --- Sign in ----------------------------------------------------------------

/// The sign in panel that drops down from the top bar.
pub fn dropdown(frame: Frame, model: Model) -> Frame {
  let d = frame.design
  let w = 60
  let x = 237 - w
  let y = 4
  let h = forms.auth_height(model) + 7
  frame
  |> ui.scrim(x + 1, y + h, w, 1, d.ink, 0.08)
  |> ui.card(x, y, w, h)
  |> ui.text(x + 3, y + 1, "Sign in to your switchboard", ink(d.ink) |> ui.bold)
  |> ui.text(x + w - 9, y + 2, "esc ✕", ink(d.muted))
  |> ui.hot(x + w - 9, y + 2, 5, 1, model.CloseAuth)
  |> ui.text(x + 3, y + 2, "your switches follow you", ink(d.muted))
  |> ui.divider(x, y + 3, w)
  |> forms.auth(x + 3, y + 5, w - 6, model)
}

// --- Policy -----------------------------------------------------------------

const every = [
  "ReadFile", "WriteFile", "AppendFile", "DeleteFile", "MakeDirectory",
  "ReadDirectory", "Fetch", "Env", "StandardOut", "StandardError", "Now",
  "Random", "Sleep", "Flip",
]

pub fn policy(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 4
  let frame =
    ui.letters(frame, left, y + 2, "POLICY", 1, [d.ink]).0
    |> ui.text(
      left + 40,
      y + 3,
      "Every effect the command line can perform. A program, an agent or a schedule only ever gets what this allows.",
      ink(d.muted),
    )
  let tw = 150
  let ty = y + 7
  let frame =
    frame
    |> agency.label(left, ty, "EFFECT")
    |> agency.label(left + 16, ty, "TAKES")
    |> agency.label(left + 62, ty, "RULE")
    |> agency.label(left + 94, ty, "THE PROGRAM GETS")
    |> ui.rule(left, ty + 1, tw, d.line)
  let frame =
    list.index_fold(every, frame, fn(frame, label, i) {
      let row = ty + 2 + i * 3
      let rule = model.rule_of(model, label)
      let gets = case rule {
        Pass -> "the real reply, " <> forms.ellipsis(lower(label), 36)
        _ -> reply(label, rule)
      }
      frame
      |> ui.text(left, row, "●", ink(agency.rule_color(t, rule)))
      |> ui.text(left + 2, row, label, ink(d.ink) |> ui.bold)
      |> ui.text(left + 2, row + 1, about(label), ink(d.muted))
      |> ui.text(left + 16, row, forms.ellipsis(lift(label), 44), ink(d.muted))
      |> agency.switch(left + 62, row, label, rule, 9)
      |> ui.text(left + 94, row, forms.ellipsis(gets, tw - 94), ink(d.ink))
    })
  let px = left + tw + 4
  policy_panel(frame, px, y + 6, x + w - px - 3, h - 7, model, every)
}
