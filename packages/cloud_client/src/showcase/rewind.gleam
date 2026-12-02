//// Rewind: every run is a recording.
////
//// A run's effects and their replies are kept with the reference of the code that ran,
//// so any run can be replayed exactly, compared with another, or restored.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import showcase/agency
import showcase/canvas.{type Rgb}
import showcase/forms
import showcase/gate
import showcase/inspect
import showcase/model.{type Model}
import showcase/reference
import showcase/ui.{type Frame, Primary, Secondary, ink, on}

pub type Revision {
  Revision(when: String, by: String, message: String, code: String)
}

const read =
  "let notes = match perform ReadFile({path: \"notes/today.md\", offset: 0, limit: 100000}) {
  Ok(bytes) -> { bytes }
  Error(_) -> { !string_to_binary(\"\") }
}
"

pub fn revisions() -> List(Revision) {
  [
    Revision(
      "Mon 09:02",
      "ada",
      "first draft",
      "let _ = perform StandardOut(\"good morning\")\n{}",
    ),
    Revision(
      "Mon 09:20",
      "ada",
      "return the time",
      "let now = perform Now({})\nlet _ = perform StandardOut(\"good morning\")\nnow",
    ),
    Revision(
      "Tue 11:45",
      "lin",
      "read today's notes",
      "let now = perform Now({})\n"
        <> read
        <> "let _ = perform StandardOut(\"good morning\")\nnow",
    ),
    Revision(
      "Wed 08:10",
      "ada",
      "save a digest",
      "let now = perform Now({})\n"
        <> read
        <> "let saved = perform WriteFile({path: \"digest.md\", contents: notes})\nlet _ = perform StandardOut(\"good morning\")\nsaved",
    ),
    Revision(
      "Thu 16:33",
      "sam",
      "add a daily tip",
      "let now = perform Now({})\n"
        <> read
        <> "let saved = perform WriteFile({path: \"digest.md\", contents: notes})\nlet tip = perform Random(3)\nlet _ = perform StandardOut(!int_to_string(tip))\nsaved",
    ),
    Revision(
      "today 10:42",
      "ada",
      "stop printing",
      "let now = perform Now({})\n"
        <> read
        <> "let saved = perform WriteFile({path: \"digest.md\", contents: notes})\nlet tip = perform Random(3)\nsaved",
    ),
  ]
}

/// The revision on show, `j` goes back in time and `k` forward. The newest is shown first.
fn current(model: Model) -> Int {
  let n = list.length(revisions())
  n - 1 - model.selected % n
}

fn revision(i: Int) -> Revision {
  case list.drop(revisions(), i) {
    [r, ..] -> r
    [] -> Revision("", "", "", "")
  }
}

fn color(frame: Frame, i: Int) -> Rgb {
  agency.nth(agency.tones(frame.design).bright, i)
}

fn soft(frame: Frame, i: Int) -> Rgb {
  agency.nth(agency.tones(frame.design).soft, i)
}

fn short(code: String) -> String {
  case reference.of(code) {
    Ok(cid) -> "#" <> string.slice(cid, 0, 8) <> "…" <> string.slice(cid, -6, 6)
    Error(Nil) -> ""
  }
}

// --- Differences ----------------------------------------------------------------

pub type Change {
  Same(String)
  Added(String)
  Removed(String)
}

/// Lines of two programs, matched by their longest common subsequence.
pub fn diff(before: String, after: String) -> List(Change) {
  walk(string.split(before, "\n"), string.split(after, "\n"))
}

fn walk(a: List(String), b: List(String)) -> List(Change) {
  case a, b {
    [], _ -> list.map(b, Added)
    _, [] -> list.map(a, Removed)
    [x, ..xs], [y, ..ys] if x == y -> [Same(x), ..walk(xs, ys)]
    [x, ..xs], [y, ..ys] ->
      case common(xs, b) >= common(a, ys) {
        True -> [Removed(x), ..walk(xs, b)]
        False -> [Added(y), ..walk(a, ys)]
      }
  }
}

fn common(a: List(String), b: List(String)) -> Int {
  case a, b {
    [], _ | _, [] -> 0
    [x, ..xs], [y, ..ys] if x == y -> 1 + common(xs, ys)
    [_, ..xs], [_, ..ys] -> int.max(common(xs, b), common(a, ys))
  }
}

// --- Home -------------------------------------------------------------------

pub fn home(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let main = 172
  let left = x + 6
  let top = y + 3
  let frame =
    agency.eyebrow(frame, left, top, "EYG CLOUD", "every run is a recording")
  let #(frame, below) = agency.headline(frame, left, top + 2, 2)
  let frame = recorder(frame, left + 116, top + 2, main - 122, model)
  let frame =
    frame
    |> ui.text(left, below + 1, d.tagline, ink(d.ink) |> ui.bold)
  // The ribbon of revisions
  let ry = below + 4
  let all = revisions()
  let n = list.length(all)
  let chosen = current(model)
  let tile_w = { main - 6 - { n - 1 } } / n
  let frame =
    list.index_fold(all, frame, fn(frame, r, i) {
      let tx = left + i * { tile_w + 1 }
      let selected = i == chosen
      let frame = case selected {
        True ->
          frame
          |> ui.fill(tx, ry + 1, tile_w, 5, soft(frame, i))
          |> ui.text(tx + tile_w / 2, ry, "▼", ink(color(frame, i)))
        False -> ui.fill(frame, tx, ry + 1, tile_w, 5, d.panel)
      }
      frame
      |> ui.fill(tx, ry + 1, tile_w, 1, color(frame, i))
      |> ui.text(
        tx + 1,
        ry + 2,
        "r" <> int.to_string(i + 1),
        ink(d.ink) |> ui.bold,
      )
      |> ui.text(tx + 4, ry + 2, r.when, ink(d.muted))
      |> ui.text(
        tx + 1,
        ry + 3,
        forms.ellipsis(r.message, tile_w - 2),
        ink(d.ink),
      )
      |> ui.text(tx + 1, ry + 4, short(r.code), ink(d.muted))
      |> ui.hot(tx, ry, tile_w, 6, model.Select(n - 1 - i))
    })
  let frame =
    frame
    |> ui.text(left, ry + 6, "older", ink(d.muted))
    |> ui.text(left + main - 12, ry + 6, "newer", ink(d.muted))
    |> ui.text(left + 70, ry + 6, "j k to move through time", ink(d.muted))
  // The revision on show
  let r = revision(chosen)
  let iy = ry + 9
  let frame = details(frame, left, iy, main - 6, model, chosen)
  // Three facts
  let facts = [
    #("Recorded", "Every effect and its reply is kept."),
    #("Replayable", "Replies are fed back, so a run repeats exactly."),
    #("Restorable", "Going back is a new revision. Nothing is lost."),
  ]
  let fy = y + h - 3
  let frame =
    list.index_fold(facts, frame, fn(frame, fact, i) {
      let fx = left + i * 56
      frame
      |> ui.fill(fx, fy, 1, 2, color(frame, i * 3))
      |> ui.text(fx + 2, fy, fact.0, ink(d.ink) |> ui.bold)
      |> ui.text(fx + 2, fy + 1, fact.1, ink(d.muted))
    })
  let _ = r
  aside(frame, x + main + 4, y, x + w - main - 4, h, model)
}

/// A strip of every run, its height the number of effects, coloured by revision.
fn recorder(frame: Frame, x, y, w, model: Model) -> Frame {
  let d = frame.design
  let all = revisions()
  let chosen = current(model)
  let frame =
    frame
    |> ui.text(x, y, "●", ink(agency.tones(d).deny))
    |> ui.text(x + 2, y, "REC", ink(d.ink) |> ui.bold)
    |> ui.text(x + 6, y, "runs this week", ink(d.muted))
  // Runs, a few for each revision
  let bars =
    list.index_map(all, fn(r, i) {
      let effects = case inspect.inspect(r.code) {
        Ok(report) -> list.length(report.effects)
        Error(_) -> 1
      }
      list.map([0, 1, 2, 3], fn(k) {
        #(i, int.max(1, effects * 2 - { k * 5 + i * 3 } % 4))
      })
    })
    |> list.flatten
  let base = y + 12
  list.index_fold(bars, frame, fn(frame, bar, k) {
    let bx = x + k * 2
    case bx < x + w {
      False -> frame
      True -> {
        let #(i, height) = bar
        let c = case i == chosen {
          True -> color(frame, i)
          False -> canvas.mix(color(frame, i), d.page, 0.55)
        }
        ui.picture(
          frame,
          bx,
          base - 5,
          1,
          5,
          [
            canvas.rect(
              0.0,
              int.to_float(10 - height),
              1.0,
              int.to_float(height),
              c,
            ),
          ],
          canvas.View(0.0, 0.0, 1.0, 10.0),
        )
      }
    }
  })
  |> ui.rule(x, base, w, d.line)
  |> ui.text(
    x,
    base + 1,
    "each bar is a run, its height the effects it made",
    ink(d.muted),
  )
}

/// A revision: its code, what its last run did and the three things you can do with it.
fn details(frame: Frame, x, y, w, model: Model, i: Int) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let r = revision(i)
  let lines = list.length(string.split(r.code, "\n"))
  let cw = 96
  let frame =
    frame
    |> ui.fill(x, y, 2, lines + 4, color(frame, i))
    |> ui.text(
      x + 4,
      y,
      "r" <> int.to_string(i + 1),
      ink(color(frame, i)) |> ui.bold,
    )
    |> ui.text(x + 8, y, r.message, ink(d.ink) |> ui.bold)
    |> ui.text(
      x + 9 + ui.len(r.message),
      y,
      "· " <> r.by <> " · " <> r.when,
      ink(d.muted),
    )
    |> agency.code(x + 4, y + 2, cw, lines + 2, r.code, False, d.panel)
  let sx = x + cw + 8
  let sw = w - cw - 8
  let trace = gate.run(r.code, model.rule_of(model, _))
  let frame =
    frame
    |> agency.label(sx, y, "ITS LAST RUN, AS RECORDED")
  let frame =
    list.index_fold(trace.steps, frame, fn(frame, step, k) {
      case k < 5 {
        False -> frame
        True -> {
          let row = y + 2 + k
          frame
          |> ui.text(sx, row, step.label, ink(d.ink) |> ui.bold)
          |> ui.text(
            sx + 13,
            row,
            forms.ellipsis("→ " <> step.reply, sw - 13),
            ink(d.muted),
          )
        }
      }
    })
  let by = y + 3 + int.min(5, list.length(trace.steps))
  let frame = case model.tried {
    True -> {
      let again = gate.run(r.code, model.rule_of(model, _))
      let same = again.outcome == trace.outcome && again.steps == trace.steps
      case same {
        True ->
          ui.text(
            frame,
            sx,
            by,
            "✓ replayed, every reply and the result are identical",
            ink(t.pass) |> ui.bold,
          )
        False -> ui.text(frame, sx, by, "✕ the replay differs", ink(t.deny))
      }
    }
    False ->
      ui.text(
        frame,
        sx,
        by,
        forms.ellipsis(
          case trace.outcome {
            gate.Returned(value) -> "returned " <> value
            gate.Stopped(reason) -> "stopped " <> reason
            gate.Unparsed(reason) -> reason
          },
          sw,
        ),
        ink(d.ink),
      )
  }
  let #(frame, bw) =
    ui.button(frame, sx, by + 2, "r Replay", Primary, False, model.Try)
  let #(frame, cw2) =
    ui.button(
      frame,
      sx + bw + 1,
      by + 2,
      "Compare",
      Secondary,
      False,
      model.Go(model.Timeline),
    )
  ui.button(
    frame,
    sx + bw + cw2 + 2,
    by + 2,
    "Restore",
    Secondary,
    False,
    model.Go(model.Timeline),
  ).0
}

/// The sign in column, always on show.
fn aside(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let frame =
    frame
    |> ui.fill(x, y, w, h, d.panel)
    |> ui.fill(x, y, 1, h, d.line)
  let ix = x + 4
  let iw = w - 7
  let frame = case model.user {
    None ->
      frame
      |> ui.text(ix, y + 3, "Keep your history", ink(d.ink) |> ui.bold)
      |> ui.text(ix, y + 4, "Runs are kept for 90 days.", ink(d.muted))
    Some(_) ->
      frame
      |> ui.text(ix, y + 3, "Your history", ink(d.ink) |> ui.bold)
  }
  let frame = forms.auth(frame, ix, y + 6, iw, model)
  let wy = y + 7 + forms.auth_height(model)
  let kept = [
    "every effect and its reply",
    "the code, by its reference",
    "who ran it, and when",
    "what the policy said",
  ]
  let frame =
    frame
    |> ui.rule(ix, wy, iw, d.line)
    |> agency.label(ix, wy + 2, "WHAT IS RECORDED")
  list.index_fold(kept, frame, fn(frame, line, i) {
    frame
    |> ui.text(ix, wy + 4 + i, "■", ink(agency.nth(t.bright, i * 2)))
    |> ui.text(ix + 2, wy + 4 + i, line, ink(d.ink))
  })
}

// --- Timeline ---------------------------------------------------------------

pub fn timeline(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 4
  let all = revisions()
  let n = list.length(all)
  let chosen = current(model)
  let frame =
    ui.letters(frame, left, y + 2, "TIMELINE", 1, d.headline_fill).0
    |> ui.text(
      left + 52,
      y + 3,
      "digest.eyg · every revision, what changed, and what each run was given",
      ink(d.muted),
    )
  // The revisions, newest at the top
  let lw = 44
  let frame =
    list.index_fold(list.reverse(all), frame, fn(frame, r, k) {
      let i = n - 1 - k
      let row = y + 8 + k * 4
      let selected = i == chosen
      let frame = case selected {
        True -> ui.fill(frame, left, row, lw, 3, soft(frame, i))
        False -> frame
      }
      let frame = case k < n - 1 {
        True ->
          ui.fill(
            frame,
            left + 1,
            row + 1,
            1,
            4,
            canvas.mix(color(frame, i), d.page, 0.5),
          )
        False -> frame
      }
      frame
      |> ui.text(left, row, "●", ink(color(frame, i)))
      |> ui.text(
        left + 3,
        row,
        "r" <> int.to_string(i + 1),
        ink(d.ink) |> ui.bold,
      )
      |> ui.text(left + 7, row, r.message, ink(d.ink))
      |> ui.text(left + 3, row + 1, r.by <> " · " <> r.when, ink(d.muted))
      |> ui.text(left + 3, row + 2, short(r.code), ink(d.muted))
      |> ui.hot(left, row, lw, 3, model.Select(k))
    })
  // What changed
  let cx = left + lw + 4
  let cw = 104
  let r = revision(chosen)
  let before = case chosen {
    0 -> ""
    _ -> revision(chosen - 1).code
  }
  let changes = diff(before, r.code)
  let frame =
    frame
    |> agency.label(cx, y + 8, "WHAT CHANGED")
    |> ui.text(
      cx + 14,
      y + 8,
      case chosen {
        0 -> "r1 is the first revision"
        _ -> "r" <> int.to_string(chosen) <> " → r" <> int.to_string(chosen + 1)
      },
      ink(d.muted),
    )
    |> ui.fill(cx, y + 9, cw, list.length(changes) + 2, d.panel)
  let frame =
    list.index_fold(changes, frame, fn(frame, change, k) {
      let row = y + 10 + k
      let #(mark, text, fg, bg) = case change {
        Same(line) -> #(" ", line, d.ink, d.panel)
        Added(line) -> #("+", line, d.ink, canvas.tint(t.pass, 0.85))
        Removed(line) -> #("-", line, d.muted, canvas.tint(t.deny, 0.86))
      }
      frame
      |> ui.fill(cx, row, cw, 1, bg)
      |> ui.text(cx + 1, row, mark, ink(fg) |> on(bg) |> ui.bold)
      |> ui.text(cx + 3, row, forms.ellipsis(text, cw - 4), ink(fg) |> on(bg))
    })
  let ay = y + 12 + list.length(changes)
  let added =
    list.count(changes, fn(c) {
      case c {
        Added(_) -> True
        _ -> False
      }
    })
  let removed =
    list.count(changes, fn(c) {
      case c {
        Removed(_) -> True
        _ -> False
      }
    })
  let frame =
    frame
    |> ui.text(cx, ay, "+" <> int.to_string(added), ink(t.pass) |> ui.bold)
    |> ui.text(
      cx + 5,
      ay,
      "-" <> int.to_string(removed),
      ink(t.deny) |> ui.bold,
    )
    |> ui.text(cx + 10, ay, "lines · reference " <> short(r.code), ink(d.muted))
  // Effects before and after
  let effects = fn(code) {
    case inspect.inspect(code) {
      Ok(report) -> list.map(report.effects, fn(e) { e.label })
      Error(_) -> []
    }
  }
  let now = effects(r.code)
  let then = effects(before)
  let gained = list.filter(now, fn(e) { !list.contains(then, e) })
  let lost = list.filter(then, fn(e) { !list.contains(now, e) })
  let frame =
    frame
    |> agency.label(cx, ay + 2, "EFFECTS")
    |> ui.text(cx + 9, ay + 2, string.join(now, " · "), ink(d.ink))
    |> ui.text(
      cx + 9,
      ay + 3,
      case gained, lost {
        [], [] -> "the same effects as before"
        _, _ ->
          string.join(
            list.append(
              list.map(gained, fn(e) { "+ " <> e }),
              list.map(lost, fn(e) { "- " <> e }),
            ),
            "  ",
          )
      },
      ink(case gained {
        [] -> d.muted
        _ -> t.mock
      }),
    )
  // The runs side by side
  let sy = ay + 5
  let frame = case chosen {
    0 -> frame
    _ -> {
      let earlier = gate.run(before, model.rule_of(model, _))
      let later = gate.run(r.code, model.rule_of(model, _))
      let half = { cw - 2 } / 2
      let frame =
        frame
        |> agency.label(cx, sy, "THEIR RUNS SIDE BY SIDE")
        |> ui.text(
          cx,
          sy + 2,
          "r" <> int.to_string(chosen),
          ink(color(frame, chosen - 1)) |> ui.bold,
        )
        |> ui.text(
          cx + half + 2,
          sy + 2,
          "r" <> int.to_string(chosen + 1),
          ink(color(frame, chosen)) |> ui.bold,
        )
      let rows = int.max(list.length(earlier.steps), list.length(later.steps))
      let step_at = fn(steps: List(gate.Step), k) {
        case list.drop(steps, k) {
          [step, ..] -> Some(step)
          [] -> None
        }
      }
      let cell = fn(
        frame,
        x,
        row,
        step: option.Option(gate.Step),
        other: option.Option(gate.Step),
      ) {
        let differs = case step, other {
          Some(a), Some(b) -> a.label != b.label || a.reply != b.reply
          _, _ -> True
        }
        let bg = case differs {
          True -> canvas.tint(t.mock, 0.88)
          False -> d.panel
        }
        let frame = ui.fill(frame, x, row, half, 1, bg)
        case step {
          Some(step) ->
            frame
            |> ui.text(x + 1, row, step.label, ink(d.ink) |> on(bg) |> ui.bold)
            |> ui.text(
              x + 15,
              row,
              forms.ellipsis(step.reply, half - 16),
              ink(d.muted) |> on(bg),
            )
          None -> ui.text(frame, x + 1, row, "nothing", ink(d.muted) |> on(bg))
        }
      }
      list.fold(
        list.repeat(Nil, rows) |> list.index_map(fn(_, k) { k }),
        frame,
        fn(frame, k) {
          let a = step_at(earlier.steps, k)
          let b = step_at(later.steps, k)
          frame
          |> cell(cx, sy + 3 + k, a, b)
          |> cell(cx + half + 2, sy + 3 + k, b, a)
        },
      )
      |> ui.text(
        cx,
        sy + 4 + rows,
        "highlighted where the runs differ, both from their recordings",
        ink(d.muted),
      )
    }
  }
  // The run
  let rx = cx + cw + 4
  let rw = x + w - rx - 3
  let frame = ui.card(frame, rx, y + 7, rw, h - 8)
  let trace = gate.run(r.code, model.rule_of(model, _))
  let frame =
    frame
    |> agency.label(rx + 3, y + 8, "RECORDED RUN")
    |> ui.text(
      rx + 3,
      y + 9,
      "r" <> int.to_string(chosen + 1) <> " · " <> r.when,
      ink(d.muted),
    )
    |> ui.divider(rx, y + 10, rw)
  let frame =
    list.index_fold(trace.steps, frame, fn(frame, step, k) {
      let row = y + 12 + k * 3
      frame
      |> ui.text(
        rx + 3,
        row,
        int.to_string(k + 1),
        ink(color(frame, chosen)) |> ui.bold,
      )
      |> ui.text(rx + 6, row, step.label, ink(d.ink) |> ui.bold)
      |> ui.text(
        rx + 6,
        row + 1,
        forms.ellipsis("gave back " <> step.reply, rw - 9),
        ink(d.muted),
      )
    })
  let oy = y + 13 + list.length(trace.steps) * 3
  let frame =
    frame
    |> ui.text(
      rx + 3,
      oy,
      forms.ellipsis(
        case trace.outcome {
          gate.Returned(value) -> "returned " <> value
          gate.Stopped(reason) -> "stopped " <> reason
          gate.Unparsed(reason) -> reason
        },
        rw - 6,
      ),
      ink(d.ink) |> ui.bold,
    )
  let #(frame, _) =
    ui.button(frame, rx + 3, oy + 2, "r Replay", Primary, False, model.Try)
  let frame = case model.tried {
    True ->
      ui.text(
        frame,
        rx + 3,
        oy + 4,
        "✓ identical to the recording",
        ink(t.pass) |> ui.bold,
      )
    False ->
      ui.text(
        frame,
        rx + 3,
        oy + 4,
        "feeds the recorded replies back in",
        ink(d.muted),
      )
  }
  // Restoring
  let fy = oy + 7
  let next = "r" <> int.to_string(n + 1)
  let frame =
    frame
    |> ui.divider(rx, fy, rw)
    |> agency.label(rx + 3, fy + 2, "RESTORE")
  let #(frame, used) =
    ui.paragraph(
      frame,
      rx + 3,
      fy + 4,
      rw - 6,
      case chosen == n - 1 {
        True -> "This is the newest revision, there is nothing to go back to."
        False ->
          "Restoring r"
          <> int.to_string(chosen + 1)
          <> " makes it "
          <> next
          <> ". Every revision after it stays in the timeline, so the present is never lost."
      },
      ink(d.ink),
    )
  let _ = used
  frame
}

pub fn key(model: Model, key: String) -> option.Option(model.Action) {
  case model.page, key {
    model.Timeline, "r" -> Some(model.Try)
    model.Home, "r" -> Some(model.Try)
    _, _ -> None
  }
}

pub fn page_keys(page: model.Page) -> List(#(String, String)) {
  case page {
    model.Timeline -> [#("r", "replay")]
    _ -> []
  }
}
