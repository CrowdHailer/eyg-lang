//// The light designs keep text readable: WCAG AA, a contrast of at least 4.5.

import gleam/float
import gleam/list
import gleeunit/should
import showcase/agency
import showcase/canvas.{type Rgb}
import showcase/design

fn channel(c: Float) -> Float {
  let c = c /. 255.0
  case c <=. 0.03928 {
    True -> c /. 12.92
    False -> {
      let assert Ok(v) = float.power({ c +. 0.055 } /. 1.055, 2.4)
      v
    }
  }
}

fn luminance(c: Rgb) -> Float {
  0.2126 *. channel(c.r) +. 0.7152 *. channel(c.g) +. 0.0722 *. channel(c.b)
}

fn contrast(a: Rgb, b: Rgb) -> Float {
  let la = luminance(a)
  let lb = luminance(b)
  { float.max(la, lb) +. 0.05 } /. { float.min(la, lb) +. 0.05 }
}

fn readable(name: String, a: Rgb, b: Rgb) {
  let ratio = contrast(a, b)
  case ratio >=. 4.5 {
    True -> Nil
    False -> {
      echo #(name, canvas.to_hex(a), canvas.to_hex(b), ratio)
      should.fail()
    }
  }
}

fn light_designs() {
  design.all() |> list.filter(design.is_second)
}

pub fn there_are_five_light_designs_test() {
  light_designs() |> list.length |> should.equal(5)
  list.each(light_designs(), fn(d) { design.is_dark(d) |> should.be_false })
}

pub fn text_is_readable_test() {
  list.each(light_designs(), fn(d) {
    readable(d.name <> " ink on page", d.ink, d.page)
    readable(d.name <> " ink on panel", d.ink, d.panel)
    readable(d.name <> " muted on page", d.muted, d.page)
    readable(d.name <> " muted on panel", d.muted, d.panel)
    readable(d.name <> " accent on page", d.accent, d.page)
    readable(d.name <> " button", d.on_accent, d.accent)
  })
}

pub fn rules_are_readable_test() {
  list.each(light_designs(), fn(d) {
    let t = agency.tones(d)
    list.each([t.pass, t.mock, t.deny], fn(rule) {
      readable(d.name <> " label on a rule", t.on_rule, rule)
    })
    // Switchboard only shows rules as lights and switches, the others write with them.
    case d.login {
      design.Dropdown -> Nil
      _ ->
        list.each([t.pass, t.mock, t.deny], fn(rule) {
          readable(d.name <> " rule as text", rule, d.page)
        })
    }
  })
}
