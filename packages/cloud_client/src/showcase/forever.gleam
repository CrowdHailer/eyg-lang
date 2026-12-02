//// Forever: code with a reference that never changes.
////
//// Every program has a content reference, drawn here as a quilt square made from the reference itself.
//// Names are handles that people claim, and a pinned reference means the same code for good.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import showcase/agency
import showcase/canvas.{type Rgb}
import showcase/forms
import showcase/model.{type Model}
import showcase/reference
import showcase/ui.{type Frame, Primary, Quiet, ink, on}

// --- Quilt squares ----------------------------------------------------------------

const alphabet = "abcdefghijklmnopqrstuvwxyz234567"

/// The base32 digits of a reference, after the prefix every reference shares.
fn digits(cid: String) -> List(Int) {
  string.drop_start(cid, 9)
  |> string.to_graphemes
  |> list.map(fn(c) {
    case string.split_once(alphabet, c) {
      Ok(#(before, _)) -> string.length(before)
      Error(Nil) -> 0
    }
  })
}

/// The colours of a reference's square, a bright one on its soft partner.
fn colors(frame: Frame, cid: String) -> #(Rgb, Rgb) {
  let t = agency.tones(frame.design)
  let i = case digits(cid) {
    [a, b, c, ..] -> a * 3 + b * 7 + c
    _ -> 0
  }
  #(agency.nth(t.bright, i), agency.nth(t.soft, i))
}

/// A five by five square, mirrored, drawn from a reference. Each of its cells is `k` rows tall.
pub fn square(frame: Frame, x, y, cid: String, k: Int) -> Frame {
  let #(bright, soft) = colors(frame, cid)
  let bits = list.drop(digits(cid), 2)
  let frame = ui.fill(frame, x, y, 10 * k + 4, 5 * k + 2, soft)
  list.index_fold(list.take(bits, 15), frame, fn(frame, bit, i) {
    let row = i / 3
    let col = i % 3
    case bit % 2 == 0 {
      False -> frame
      True ->
        frame
        |> ui.fill(x + 2 + col * 2 * k, y + 1 + row * k, 2 * k, k, bright)
        |> ui.fill(
          x + 2 + { 4 - col } * 2 * k,
          y + 1 + row * k,
          2 * k,
          k,
          bright,
        )
    }
  })
}

fn cid_of(code: String) -> String {
  case reference.of(code) {
    Ok(cid) -> cid
    Error(Nil) -> ""
  }
}

/// Packages in the quilt, with a version each.
const packages = [
  #("standard", 9),
  #("json", 4),
  #("http", 6),
  #("fs", 3),
  #("option", 2),
  #("overlay", 5),
  #("spotless", 1),
  #("aok", 3),
  #("catfact", 2),
  #("edit", 7),
  #("eyg", 12),
  #("string", 4),
  #("list", 8),
  #("dag_json", 2),
  #("cid", 3),
  #("html", 5),
  #("css", 2),
  #("test", 6),
  #("time", 1),
  #("random", 2),
  #("crypto", 3),
]

/// Stand in code for a release, so each version has its own reference.
fn release(name: String, version: Int) -> String {
  "{name: \"" <> name <> "\", version: " <> int.to_string(version) <> "}"
}

// --- Home -------------------------------------------------------------------

pub fn home(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let left = x + 6
  let frame =
    agency.eyebrow(frame, left, y + 3, "EYG CLOUD", "code that keeps working")
  let #(frame, below) = agency.headline(frame, left, y + 5, 2)
  let frame =
    ui.paragraph(frame, left, below + 1, 120, d.tagline, ink(d.ink) |> ui.bold).0
  // Claiming a handle
  let frame = claim(frame, left, below + 5, 178, model)
  // A live reference
  let frame = live(frame, left, below + 15, 178, 16, model)
  // What forever takes
  let facts = [
    #("Content addressed", "Code is fetched by what it is, not where it is."),
    #("Signed handles", "A person stands behind every name."),
    #("Pinned by default", "Shared code names exact versions."),
  ]
  let t = agency.tones(d)
  let fy = y + h - 3
  let frame =
    list.index_fold(facts, frame, fn(frame, fact, i) {
      let fx = left + i * 60
      frame
      |> ui.fill(fx, fy, 1, 2, agency.nth(t.bright, i * 2))
      |> ui.text(fx + 2, fy, fact.0, ink(d.ink) |> ui.bold)
      |> ui.text(fx + 2, fy + 1, fact.1, ink(d.muted))
    })
  // The quilt
  let qx = left + 184
  quilt(frame, qx, y + 1, x + w - qx - 1, h - 1)
}

/// The sign up bar: a handle, an email and a password, side by side.
fn claim(frame: Frame, x, y, w, model: Model) -> Frame {
  let d = frame.design
  let frame = ui.card(frame, x, y, w, 7)
  let ix = x + 3
  case model.user {
    Some(#(email, handle)) ->
      frame
      |> ui.text(ix, y + 2, "@" <> handle, ink(d.accent) |> ui.bold)
      |> ui.text(
        ix + 2 + ui.len(handle),
        y + 2,
        "is yours, signed in as " <> email,
        ink(d.muted),
      )
      |> ui.text(
        ix,
        y + 4,
        "Everything you publish is signed by your handle.",
        ink(d.ink),
      )
      |> ui.button(ix + 60, y + 4, "Sign out", Quiet, False, model.SignOut)
      |> fn(r) { r.0 }
    None -> {
      let signing_up = model.mode == model.SignUp
      let title = case signing_up {
        True -> "Claim your handle"
        False -> "Sign in"
      }
      let frame =
        frame
        |> ui.text(ix, y + 1, title, ink(d.ink) |> ui.bold)
        |> ui.button(
          ix + ui.len(title) + 1,
          y + 1,
          case signing_up {
            True -> "have one? sign in"
            False -> "new? claim a handle"
          },
          Quiet,
          forms.focused(model, model.Switch),
          model.Auth(case signing_up {
            True -> model.SignIn
            False -> model.SignUp
          }),
        )
        |> fn(r) { r.0 }
      let fields = case signing_up {
        True -> [
          #("Handle", model.organisation, False, model.Organisation, "@ada", 30),
          #("Email", model.email, False, model.Email, "you@example.com", 46),
          #(
            "Password",
            model.password,
            True,
            model.Password,
            "at least 8 characters",
            40,
          ),
        ]
        False -> [
          #("Email", model.email, False, model.Email, "you@example.com", 56),
          #(
            "Password",
            model.password,
            True,
            model.Password,
            "at least 8 characters",
            60,
          ),
        ]
      }
      let #(frame, fx) =
        list.fold(fields, #(frame, ix), fn(acc, f) {
          let #(frame, fx) = acc
          let #(label, value, secret, focus, placeholder, fw) = f
          #(
            ui.field(
              frame,
              x: fx,
              y: y + 3,
              w: fw,
              label:,
              value:,
              secret:,
              focused: forms.focused(model, focus),
              placeholder:,
              action: model.Focus(focus),
            ),
            fx + fw + 2,
          )
        })
      let label = case signing_up {
        True -> "Claim →"
        False -> "Sign in →"
      }
      let frame =
        ui.button(
          frame,
          fx,
          y + 4,
          label,
          Primary,
          forms.focused(model, model.Submit),
          model.SubmitAuth,
        ).0
      case model.problem {
        Some(problem) ->
          ui.text(
            frame,
            ix,
            y + 6,
            forms.ellipsis(problem, w - 6),
            ink(agency.tones(d).deny),
          )
        None -> frame
      }
    }
  }
}

/// A program and its reference, the reference changes as you type.
fn live(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let editing = model.focus == Some(model.Program)
  let cw = 104
  let lines = list.length(string.split(model.program, "\n"))
  let ch = int.min(h - 2, int.max(lines + 2, 12))
  let cid = cid_of(model.program)
  let frame =
    frame
    |> agency.label(x, y, "TRY IT")
    |> ui.text(
      x + 8,
      y,
      case editing {
        True -> "editing, esc when done"
        False -> "press e, or click the code, and change anything"
      },
      ink(case editing {
        True -> d.accent
        False -> d.muted
      }),
    )
    |> agency.code(x, y + 1, cw, ch, model.program, editing, d.panel)
    |> ui.hot(x, y + 1, cw, ch, model.Focus(model.Program))
  let sx = x + cw + 4
  let frame =
    frame
    |> agency.label(sx, y, "ITS REFERENCE")
    |> square(sx, y + 1, cid, 2)
  let tx = sx + 26
  let tw = x + w - tx
  let chunks = chunk(cid, tw)
  let frame =
    list.index_fold(chunks, frame, fn(frame, part, i) {
      ui.text(
        frame,
        tx,
        y + 1 + i,
        case i {
          0 -> "#" <> part
          _ -> " " <> part
        },
        ink(d.ink) |> ui.bold,
      )
    })
  let ny = y + 2 + list.length(chunks)
  ui.paragraph(
    frame,
    tx,
    ny,
    tw,
    "The hash of the code itself. Change one character and you get a new reference, keep it and it means this code forever.",
    ink(d.muted),
  ).0
}

fn chunk(s: String, w: Int) -> List(String) {
  case string.length(s) > w - 1 {
    False -> [s]
    True -> [string.slice(s, 0, w - 1), ..chunk(string.drop_start(s, w - 1), w)]
  }
}

/// Every package, as a square from its reference.
fn quilt(frame: Frame, x, y, w, h) -> Frame {
  let d = frame.design
  let frame = ui.fill(frame, x, y, w, h, d.panel)
  let across = 3
  let tile = 14
  let gap = { w - across * tile } / { across + 1 }
  list.index_fold(packages, frame, fn(frame, p, i) {
    let tx = x + gap + { i % across } * { tile + gap }
    let ty = y + 1 + { i / across } * 8
    case ty + 7 < y + h {
      False -> frame
      True -> {
        let cid = cid_of(release(p.0, p.1))
        frame
        |> square(tx, ty, cid, 1)
        |> ui.text(tx, ty + 7, forms.ellipsis("@" <> p.0, tile), ink(d.muted))
      }
    }
  })
}

// --- Packages ---------------------------------------------------------------

pub fn package(frame: Frame, x, y, w, h, model: Model) -> Frame {
  let d = frame.design
  let t = agency.tones(d)
  let left = x + 4
  let name = "standard"
  let latest = 9
  let n = latest
  let chosen = latest - model.selected % n
  let frame =
    ui.letters(frame, left, y + 2, "STANDARD", 1, d.headline_fill).0
    |> ui.text(
      left + 52,
      y + 3,
      "@standard, the standard library. Published by @ada, every version kept for good.",
      ink(d.muted),
    )
  // Versions, newest first
  let lw = 70
  let frame =
    list.fold(
      list.repeat(Nil, n) |> list.index_map(fn(_, k) { k }),
      frame,
      fn(frame, k) {
        let v = latest - k
        let row = y + 8 + k * 5
        let cid = cid_of(release(name, v))
        let selected = v == chosen
        let frame = case selected {
          True ->
            frame
            |> ui.fill(left, row, lw, 4, d.panel)
            |> ui.fill(left, row, 1, 4, d.accent)
          False -> frame
        }
        frame
        |> fn(frame) {
          let #(bright, soft) = colors(frame, cid)
          frame
          |> ui.fill(left + 2, row, 6, 4, soft)
          |> ui.fill(left + 4, row + 1, 2, 2, bright)
        }
        |> ui.text(
          left + 10,
          row,
          "version " <> int.to_string(v),
          ink(d.ink) |> ui.bold,
        )
        |> ui.text(
          left + 22,
          row,
          case v == latest {
            True -> "latest"
            False -> ""
          },
          ink(d.accent) |> ui.bold,
        )
        |> ui.text(
          left + 10,
          row + 1,
          "signed by @ada · " <> date(v),
          ink(d.muted),
        )
        |> ui.text(
          left + 10,
          row + 2,
          forms.ellipsis("#" <> cid, lw - 11),
          ink(d.muted),
        )
        |> ui.hot(left, row, lw, 4, model.Select(k))
      },
    )
  // The chosen version
  let rx = left + lw + 4
  let rw = x + w - rx - 3
  let cid = cid_of(release(name, chosen))
  let v = int.to_string(chosen)
  let frame =
    frame
    |> ui.card(rx, y + 7, rw, h - 8)
    |> square(rx + 3, y + 9, cid, 2)
  let ix = rx + 30
  let frame =
    frame
    |> ui.text(ix, y + 9, "@standard version " <> v, ink(d.ink) |> ui.bold)
    |> ui.text(ix, y + 10, "signed by @ada on " <> date(chosen), ink(d.muted))
    |> ui.text(ix, y + 12, "#" <> cid, ink(d.ink))
    |> ui.text(
      ix,
      y + 13,
      "the content reference, a hash of the code itself",
      ink(d.muted),
    )
  // Three ways to refer to it
  let forms_ = [
    #(
      "@standard",
      "the latest version",
      "Moves when a new version is published. Handy in a shell, never in shared code.",
      t.mock,
    ),
    #(
      "@standard:" <> v,
      "exactly version " <> v,
      "Fixed by number. You trust the registry to keep version "
        <> v
        <> " the same.",
      d.accent2,
    ),
    #(
      "@standard:" <> v <> ":" <> string.slice(cid, 0, 20) <> "…",
      "pinned",
      "Fixed by content. If anything changed the hash would not match, so it runs the same forever.",
      t.pass,
    ),
  ]
  let fy = y + 25
  let frame =
    frame
    |> ui.divider(rx, fy - 2, rw)
    |> agency.label(rx + 3, fy, "THREE WAYS TO USE IT")
  let frame =
    list.index_fold(forms_, frame, fn(frame, f, i) {
      let row = fy + 2 + i * 5
      let #(code, what, why, c) = f
      frame
      |> ui.fill(rx + 3, row, 1, 3, c)
      |> ui.text(rx + 6, row, code, ink(d.ink) |> on(d.field) |> ui.bold)
      |> ui.text(rx + 8 + ui.len(code), row, what, ink(d.muted))
      |> ui.text(rx + 6, row + 1, forms.ellipsis(why, rw - 9), ink(d.ink))
      |> ui.text(
        rx + 6,
        row + 2,
        case i {
          2 -> "✓ required in anything you publish"
          _ -> ""
        },
        ink(t.pass) |> ui.bold,
      )
    })
  let uy = fy + 17
  let snippet =
    "let {list, string} = @standard:"
    <> v
    <> ":"
    <> cid
    <> "\nlist.map([1, 2, 3], (x) -> { !int_multiply(x, 2) })"
  frame
  |> ui.divider(rx, uy - 1, rw)
  |> agency.label(rx + 3, uy + 1, "IN YOUR CODE")
  |> agency.code(rx + 3, uy + 2, rw - 6, 4, snippet, False, d.field)
}

fn date(v: Int) -> String {
  case v {
    9 -> "1 Dec 2026"
    8 -> "3 Nov 2026"
    7 -> "12 Sep 2026"
    6 -> "30 Jul 2026"
    5 -> "2 Jun 2026"
    4 -> "18 Apr 2026"
    3 -> "1 Feb 2026"
    2 -> "9 Dec 2025"
    _ -> "14 Oct 2025"
  }
}

pub fn key(model: Model, key: String) -> option.Option(model.Action) {
  case model.page, key {
    model.Home, "e" -> Some(model.Focus(model.Program))
    _, _ -> None
  }
}

pub fn page_keys(page: model.Page) -> List(#(String, String)) {
  case page {
    model.Home -> [#("e", "edit the code")]
    model.Package -> [#("j k", "versions")]
    _ -> []
  }
}
