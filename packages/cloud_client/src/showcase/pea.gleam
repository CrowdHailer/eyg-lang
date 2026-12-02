//// Penelopea, the EYG mascot: a pea in round glasses who checks programs with a clipboard.
//// Drawn in a 100 by 100 square, the clipboard is left empty so a form can be written on it.

import gleam/list
import showcase/canvas.{
  type Rgb, type Shape, Glow, bar, clip, disc, ellipse, flat, hex, rect, ring,
  shadow,
}

pub const outline = "#0d4a3a"

/// Where the paper of the clipboard is, in the pea's units.
pub const paper = #(57.0, 68.0, 41.0, 30.0)

pub fn view() -> canvas.View {
  canvas.View(0.0, 0.0, 100.0, 100.0)
}

/// The pea with her glasses and the clipboard she holds.
pub fn penelopea(ground: Rgb) -> List(Shape) {
  drawn(ground, True)
}

/// Penelopea with nothing in her hands.
pub fn plain(ground: Rgb) -> List(Shape) {
  drawn(ground, False)
}

fn drawn(ground: Rgb, with_clipboard: Bool) -> List(Shape) {
  let line = hex(outline)
  let body =
    canvas.Fill([hex("#8be07c"), hex("#43bf5e"), hex("#1f9a4c")], 20.0, [
      Glow(0.36, 0.26, 0.42, hex("#e4ffb8"), 0.9),
    ])
  let leaf = canvas.linear([hex("#7ddc6e"), hex("#38b357")], 0.0)
  let lens = hex("#bff0b9")
  list.flatten([
    [shadow(50.0, 96.0, 40.0, 3.6, ground, 0.7)],
    // stem and leaves
    [
      ellipse(35.0, 17.0, 15.0, 6.2, -14.0, flat(line)),
      ellipse(65.0, 17.0, 15.0, 6.2, 14.0, flat(line)),
      ellipse(35.5, 17.0, 12.4, 3.9, -14.0, leaf),
      ellipse(64.5, 17.0, 12.4, 3.9, 14.0, leaf),
      bar(50.0, 8.0, 50.0, 24.0, 4.2, line),
    ],
    // body
    [
      disc(50.0, 58.0, 38.0, line),
      canvas.orb(50.0, 58.0, 34.6, body, 1.0),
      ellipse(36.0, 33.0, 7.0, 2.6, -32.0, flat(hex("#f4ffe6"))),
    ],
    // glasses, eyes and smile
    [
      disc(36.0, 55.0, 11.4, lens),
      disc(64.0, 55.0, 11.4, lens),
      ring(36.0, 55.0, 11.4, 3.4, line),
      ring(64.0, 55.0, 11.4, 3.4, line),
      bar(46.0, 52.5, 54.0, 52.5, 3.0, line),
      disc(38.0, 57.0, 3.2, line),
      disc(62.0, 57.0, 3.2, line),
      disc(39.0, 55.8, 1.0, hex("#ffffff")),
      disc(63.0, 55.8, 1.0, hex("#ffffff")),
      clip(ring(50.0, 69.0, 4.6, 2.4, line), 40.0, 70.5, 20.0, 10.0),
    ],
    case with_clipboard {
      True -> clipboard()
      False -> []
    },
  ])
}

fn clipboard() -> List(Shape) {
  let line = hex(outline)
  let #(px, py, pw, ph) = paper
  list.flatten([
    [
      canvas.tile(
        x: px -. 3.0,
        y: py -. 3.0,
        w: pw +. 6.0,
        h: ph +. 6.0,
        fill: flat(line),
        edges: canvas.straight,
        top: 3.0,
        bottom: 3.0,
      ),
      rect(px, py, pw, ph, hex("#ffffff")),
      canvas.tile(
        x: px +. pw /. 2.0 -. 8.0,
        y: py -. 6.0,
        w: 16.0,
        h: 7.0,
        fill: flat(line),
        edges: canvas.straight,
        top: 2.0,
        bottom: 1.0,
      ),
      disc(px +. pw /. 2.0, py -. 4.0, 1.6, hex("#ffffff")),
      rect(px +. pw /. 2.0 -. 5.0, py -. 1.0, 10.0, 2.0, hex("#9be59a")),
    ],
  ])
}

/// The pea as a small mark, thirteen pixels by ten, for the top bar.
pub const mark = [
  "......lLLL...", "...LLLl......", "....ooooo....", "..ooHHGGGoo..",
  ".oHHGGGGGGGo.", "oGoooGGGoooGo", "oGowooooowoGo", "oGoooGGGoooGo",
  ".oGGGGGGGggo.", "..ooooooooo..",
]

pub fn mark_colors(c: String) -> Result(Rgb, Nil) {
  case c {
    "L" -> Ok(hex("#7ddc6e"))
    "l" -> Ok(hex("#2f9e4f"))
    "o" | "O" -> Ok(hex(outline))
    "G" -> Ok(hex("#43bf5e"))
    "g" -> Ok(hex("#2f9e4f"))
    "H" -> Ok(hex("#b5f08f"))
    "w" -> Ok(hex("#d8f7d0"))
    _ -> Error(Nil)
  }
}
