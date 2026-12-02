//// Pictures drawn with cells.
////
//// A cell is two square pixels, the top drawn with the foreground of `▀` and the bottom with its background.
//// A picture is a list of shapes in its own units, each shape changes the colour of a point or leaves what is under it.
//// Shapes are painted in order, so later shapes are on top, and see the colour under them to blend with.

import etui/buffer
import etui/geometry
import etui/style
import gleam/dict
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/set
import gleam/string

pub type Rgb {
  Rgb(r: Float, g: Float, b: Float)
}

@external(javascript, "./canvas_ffi.mjs", "sin")
pub fn sin(x: Float) -> Float

@external(javascript, "./canvas_ffi.mjs", "cos")
pub fn cos(x: Float) -> Float

@external(javascript, "./canvas_ffi.mjs", "hypot")
pub fn hypot(x: Float, y: Float) -> Float

@external(javascript, "./canvas_ffi.mjs", "draw")
fn draw_ffi(
  buffer: buffer.Buffer,
  x: Int,
  y: Int,
  width: Int,
  height: Int,
  cell: fn(Int, Int, buffer.Cell) -> Result(buffer.Cell, Nil),
) -> buffer.Buffer

/// Set every cell of `area` that `cell` returns, it is given the position in the area and the cell there now.
pub fn each(
  buffer: buffer.Buffer,
  area: geometry.Rect,
  cell: fn(Int, Int, buffer.Cell) -> Result(buffer.Cell, Nil),
) -> buffer.Buffer {
  draw_ffi(
    buffer,
    area.position.x,
    area.position.y,
    area.size.width,
    area.size.height,
    cell,
  )
}

// --- Colour -----------------------------------------------------------------

/// A colour from `#rrggbb`.
pub fn hex(code: String) -> Rgb {
  let code = case code {
    "#" <> rest -> rest
    rest -> rest
  }
  let channel = fn(start) {
    case int.base_parse(string.slice(code, start, 2), 16) {
      Ok(value) -> int.to_float(value)
      Error(Nil) -> 0.0
    }
  }
  Rgb(channel(0), channel(2), channel(4))
}

pub fn to_hex(c: Rgb) -> String {
  let channel = fn(v) {
    let s = int.to_base16(clamp_channel(v)) |> string.lowercase
    case string.length(s) {
      1 -> "0" <> s
      _ -> s
    }
  }
  "#" <> channel(c.r) <> channel(c.g) <> channel(c.b)
}

fn clamp_channel(v: Float) -> Int {
  float.round(float.clamp(v, 0.0, 255.0))
}

pub fn color(c: Rgb) -> style.Color {
  style.Rgb(clamp_channel(c.r), clamp_channel(c.g), clamp_channel(c.b))
}

pub fn from_color(c: style.Color, default: Rgb) -> Rgb {
  case c {
    style.Rgb(r, g, b) -> Rgb(int.to_float(r), int.to_float(g), int.to_float(b))
    _ -> default
  }
}

/// `a` moved toward `b` by `t`, from 0 to 1.
pub fn mix(a: Rgb, b: Rgb, t: Float) -> Rgb {
  let t = float.clamp(t, 0.0, 1.0)
  Rgb(
    a.r +. { b.r -. a.r } *. t,
    a.g +. { b.g -. a.g } *. t,
    a.b +. { b.b -. a.b } *. t,
  )
}

pub fn shade(c: Rgb, amount: Float) -> Rgb {
  mix(c, Rgb(0.0, 0.0, 0.0), amount)
}

pub fn tint(c: Rgb, amount: Float) -> Rgb {
  mix(c, Rgb(255.0, 255.0, 255.0), amount)
}

/// Perceived lightness, from 0 to 1.
pub fn luma(c: Rgb) -> Float {
  { 0.2126 *. c.r +. 0.7152 *. c.g +. 0.0722 *. c.b } /. 255.0
}

/// Hue in degrees, saturation and lightness from 0 to 1.
pub type Hsl {
  Hsl(h: Float, s: Float, l: Float)
}

pub fn to_hsl(c: Rgb) -> Hsl {
  let r = c.r /. 255.0
  let g = c.g /. 255.0
  let b = c.b /. 255.0
  let max = float.max(r, float.max(g, b))
  let min = float.min(r, float.min(g, b))
  let l = { max +. min } /. 2.0
  let d = max -. min
  case d <. 0.00001 {
    True -> Hsl(0.0, 0.0, l)
    False -> {
      let s = case l >. 0.5 {
        True -> d /. { 2.0 -. max -. min }
        False -> d /. { max +. min }
      }
      let h = case max {
        _ if max == r ->
          { g -. b }
          /. d
          +. case g <. b {
            True -> 6.0
            False -> 0.0
          }
        _ if max == g -> { b -. r } /. d +. 2.0
        _ -> { r -. g } /. d +. 4.0
      }
      Hsl(h *. 60.0, s, l)
    }
  }
}

pub fn from_hsl(c: Hsl) -> Rgb {
  let h = wrap_hue(c.h) /. 360.0
  let s = float.clamp(c.s, 0.0, 1.0)
  let l = float.clamp(c.l, 0.0, 1.0)
  case s == 0.0 {
    True -> Rgb(l *. 255.0, l *. 255.0, l *. 255.0)
    False -> {
      let q = case l <. 0.5 {
        True -> l *. { 1.0 +. s }
        False -> l +. s -. l *. s
      }
      let p = 2.0 *. l -. q
      Rgb(
        hue_channel(p, q, h +. 1.0 /. 3.0) *. 255.0,
        hue_channel(p, q, h) *. 255.0,
        hue_channel(p, q, h -. 1.0 /. 3.0) *. 255.0,
      )
    }
  }
}

fn hue_channel(p, q, t) {
  let t = case t <. 0.0, t >. 1.0 {
    True, _ -> t +. 1.0
    _, True -> t -. 1.0
    _, _ -> t
  }
  case t <. 1.0 /. 6.0, t <. 0.5, t <. 2.0 /. 3.0 {
    True, _, _ -> p +. { q -. p } *. 6.0 *. t
    _, True, _ -> q
    _, _, True -> p +. { q -. p } *. { 2.0 /. 3.0 -. t } *. 6.0
    _, _, _ -> p
  }
}

pub fn wrap_hue(h: Float) -> Float {
  let turns = float.floor(h /. 360.0)
  h -. turns *. 360.0
}

// --- Fills ------------------------------------------------------------------

/// A soft light at a point of a shape, the point and radius are fractions of the shape's width.
pub type Glow {
  Glow(x: Float, y: Float, radius: Float, color: Rgb, strength: Float)
}

/// A gradient through the stops, at an angle in degrees, 0 runs top to bottom and 90 left to right.
pub type Fill {
  Fill(stops: List(Rgb), angle: Float, glows: List(Glow))
}

pub fn flat(color: Rgb) -> Fill {
  Fill([color], 0.0, [])
}

pub fn linear(stops: List(Rgb), angle: Float) -> Fill {
  Fill(stops, angle, [])
}

pub fn glow(fill: Fill, x, y, radius, color, strength) -> Fill {
  Fill(
    ..fill,
    glows: list.append(fill.glows, [Glow(x, y, radius, color, strength)]),
  )
}

/// Recolour every colour of a fill.
pub fn grade_fill(fill: Fill, grade: fn(Rgb) -> Rgb) -> Fill {
  Fill(
    ..fill,
    stops: list.map(fill.stops, grade),
    glows: list.map(fill.glows, fn(g) { Glow(..g, color: grade(g.color)) }),
  )
}

/// The colour of a fill at `u`, `v` across a shape of `width` by `height`.
pub fn paint(
  fill: Fill,
  u: Float,
  v: Float,
  width: Float,
  height: Float,
) -> Rgb {
  let radians = fill.angle *. 3.14159265 /. 180.0
  let s = sin(radians)
  let c = cos(radians)
  let spread = float.absolute_value(s) +. float.absolute_value(c)
  let t = 0.5 +. { { u -. 0.5 } *. s +. { v -. 0.5 } *. c } /. spread
  let base = along(fill.stops, float.clamp(t, 0.0, 1.0))
  list.fold(fill.glows, base, fn(color, g) {
    let d =
      hypot({ u -. g.x } *. width, { v -. g.y } *. height)
      /. { g.radius *. width }
    let f = float.max(0.0, 1.0 -. d)
    mix(color, g.color, g.strength *. f *. f *. { 3.0 -. 2.0 *. f })
  })
}

pub fn along(stops: List(Rgb), t: Float) -> Rgb {
  case stops {
    [] -> Rgb(0.0, 0.0, 0.0)
    [only] -> only
    _ -> {
      let n = list.length(stops) - 1
      let at = t *. int.to_float(n)
      let i = int.min(float.truncate(at), n - 1)
      let rest = list.drop(stops, i)
      case rest {
        [a, b, ..] -> mix(a, b, at -. int.to_float(i))
        [a] -> a
        [] -> Rgb(0.0, 0.0, 0.0)
      }
    }
  }
}

// --- Shapes -----------------------------------------------------------------

/// A shape is given a point, the size of a pixel, both in the picture's units, and the colour under it.
pub type Shape =
  fn(Float, Float, Float, Option(Rgb)) -> Option(Rgb)

/// Edges of a tile that wave, like torn or cut paper.
pub type Edges {
  Edges(left: Bool, top: Bool, right: Bool, bottom: Bool)
}

pub const straight = Edges(False, False, False, False)

const wave_depth = 11.0

const wave_length = 52.0

fn wave(along: Float) -> Float {
  wave_depth *. { 0.5 +. 0.5 *. sin(along /. wave_length *. 6.2831853) }
}

/// A rectangle with rounded corners, `top` and `bottom` are the radius of the corners on that side.
pub fn tile(
  x x: Float,
  y y: Float,
  w w: Float,
  h h: Float,
  fill fill: Fill,
  edges edges: Edges,
  top top: Float,
  bottom bottom: Float,
) -> Shape {
  fn(px, py, _unit, under) {
    let left = case edges.left {
      True -> x +. wave(py)
      False -> x
    }
    let right = case edges.right {
      True -> x +. w -. wave(py +. 17.0)
      False -> x +. w
    }
    let upper = case edges.top {
      True -> y +. wave(px)
      False -> y
    }
    let lower = case edges.bottom {
      True -> y +. h -. wave(px +. 29.0)
      False -> y +. h
    }
    let inside =
      px >=. left
      && px <. right
      && py >=. upper
      && py <. lower
      && rounded(px, py, x, y, w, h, top, bottom)
    case inside {
      True -> Some(paint(fill, { px -. x } /. w, { py -. y } /. h, w, h))
      False -> under
    }
  }
}

fn rounded(px, py, x, y, w, h, top, bottom) {
  let corner = fn(r, cx, cy) { hypot(px -. cx, py -. cy) <=. r }
  case py <. y +. top, py >. y +. h -. bottom {
    True, _ if top >. 0.0 ->
      case px <. x +. top, px >. x +. w -. top {
        True, _ -> corner(top, x +. top, y +. top)
        _, True -> corner(top, x +. w -. top, y +. top)
        _, _ -> True
      }
    _, True if bottom >. 0.0 ->
      case px <. x +. bottom, px >. x +. w -. bottom {
        True, _ -> corner(bottom, x +. bottom, y +. h -. bottom)
        _, True -> corner(bottom, x +. w -. bottom, y +. h -. bottom)
        _, _ -> True
      }
    _, _ -> True
  }
}

/// A plain rectangle.
pub fn rect(x, y, w, h, color: Rgb) -> Shape {
  tile(
    x:,
    y:,
    w:,
    h:,
    fill: flat(color),
    edges: straight,
    top: 0.0,
    bottom: 0.0,
  )
}

/// A disc, its colour a fill across it, with a soft halo out to `halo` times its radius.
pub fn orb(x: Float, y: Float, r: Float, fill: Fill, halo: Float) -> Shape {
  fn(px, py, unit, under) {
    let d = hypot(px -. x, py -. y)
    let r = float.max(r, unit *. 0.55)
    case d <=. r {
      True ->
        Some(paint(
          fill,
          { px -. x +. r } /. { 2.0 *. r },
          { py -. y +. r } /. { 2.0 *. r },
          2.0 *. r,
          2.0 *. r,
        ))
      False ->
        case under, halo >. 1.0 && d <. r *. halo {
          Some(below), True -> {
            let f = 1.0 -. { d -. r } /. { r *. { halo -. 1.0 } }
            Some(mix(below, paint(fill, 0.5, 0.5, r, r), 0.6 *. f *. f))
          }
          _, _ -> under
        }
    }
  }
}

pub fn disc(x, y, r, color: Rgb) -> Shape {
  orb(x, y, r, flat(color), 1.0)
}

/// An ellipse turned by `angle` degrees, painted with a fill across its bounds.
pub fn ellipse(
  x: Float,
  y: Float,
  rx: Float,
  ry: Float,
  angle: Float,
  fill: Fill,
) -> Shape {
  let radians = angle *. 3.14159265 /. 180.0
  let s = sin(radians)
  let c = cos(radians)
  fn(px, py, _unit, under) {
    let dx = px -. x
    let dy = py -. y
    let u = dx *. c +. dy *. s
    let v = dy *. c -. dx *. s
    let d = { u /. rx } *. { u /. rx } +. { v /. ry } *. { v /. ry }
    case d <=. 1.0 {
      True ->
        Some(paint(
          fill,
          { dx +. rx } /. { 2.0 *. rx },
          { dy +. ry } /. { 2.0 *. ry },
          2.0 *. rx,
          2.0 *. ry,
        ))
      False -> under
    }
  }
}

/// A ring around a point.
pub fn ring(
  x: Float,
  y: Float,
  r: Float,
  thickness: Float,
  color: Rgb,
) -> Shape {
  fn(px, py, unit, under) {
    let d = hypot(px -. x, py -. y)
    case float.absolute_value(d -. r) <=. float.max(thickness, unit) /. 2.0 {
      True -> Some(color)
      False -> under
    }
  }
}

/// A line from one point to another, never thinner than a pixel.
pub fn bar(x1, y1, x2, y2, thickness: Float, color: Rgb) -> Shape {
  fn(px, py, unit, under) {
    let dx = x2 -. x1
    let dy = y2 -. y1
    let length = dx *. dx +. dy *. dy
    let t = case length >. 0.0 {
      True ->
        float.clamp(
          { { px -. x1 } *. dx +. { py -. y1 } *. dy } /. length,
          0.0,
          1.0,
        )
      False -> 0.0
    }
    let d = hypot(px -. { x1 +. t *. dx }, py -. { y1 +. t *. dy })
    case d <=. float.max(thickness /. 2.0, unit *. 0.5) {
      True -> Some(color)
      False -> under
    }
  }
}

/// Darken what is under an ellipse, softly toward its edge, like a shadow on the ground.
pub fn shadow(x, y, rx, ry, color: Rgb, strength: Float) -> Shape {
  fn(px, py, _unit, under) {
    let d = hypot({ px -. x } /. rx, { py -. y } /. ry)
    case d <. 1.0, under {
      True, Some(below) -> Some(mix(below, color, strength *. { 1.0 -. d }))
      True, None -> Some(color)
      False, _ -> under
    }
  }
}

/// Every shape moved by `dx`, `dy` and scaled about the origin by `k`.
pub fn place(shape: Shape, dx: Float, dy: Float, k: Float) -> Shape {
  fn(px, py, unit, under) {
    shape({ px -. dx } /. k, { py -. dy } /. k, unit /. k, under)
  }
}

/// Only draw a shape inside a rectangle.
pub fn clip(shape: Shape, x, y, w, h) -> Shape {
  fn(px, py, unit, under) {
    case px >=. x && px <. x +. w && py >=. y && py <. y +. h {
      True -> shape(px, py, unit, under)
      False -> under
    }
  }
}

// --- Lettering --------------------------------------------------------------

/// Letters five pixels wide and seven tall, with a pixel between them.
pub fn lettering(
  x: Float,
  y: Float,
  size: Float,
  text: String,
  fill: Fill,
) -> Shape {
  let pixels = glyph_pixels(text)
  let width = int.to_float(text_width(text)) *. size
  let height = 7.0 *. size
  fn(px, py, _unit, under) {
    let fx = float.floor({ px -. x } /. size)
    let fy = float.floor({ py -. y } /. size)
    case
      px >=. x
      && py >=. y
      && set.contains(pixels, #(float.truncate(fx), float.truncate(fy)))
    {
      True ->
        Some(paint(
          fill,
          { px -. x } /. width,
          { py -. y } /. height,
          width,
          height,
        ))
      False -> under
    }
  }
}

/// Pixels wide the lettering of a text is.
pub fn text_width(text: String) -> Int {
  int.max(0, string.length(text) * 6 - 1)
}

fn glyph_pixels(text: String) -> set.Set(#(Int, Int)) {
  let font = font()
  string.uppercase(text)
  |> string.to_graphemes
  |> list.index_fold(set.new(), fn(acc, char, i) {
    case dict.get(font, char) {
      Ok(rows) ->
        list.index_fold(rows, acc, fn(acc, row, y) {
          string.to_graphemes(row)
          |> list.index_fold(acc, fn(acc, p, x) {
            case p {
              "#" -> set.insert(acc, #(i * 6 + x, y))
              _ -> acc
            }
          })
        })
      Error(Nil) -> acc
    }
  })
}

fn font() -> dict.Dict(String, List(String)) {
  [
    #("A", ".###.#...##...#######...##...##...#"),
    #("B", "####.#...##...#####.#...##...#####."),
    #("C", ".###.#...##....#....#....#...#.###."),
    #("D", "####.#...##...##...##...##...#####."),
    #("E", "######....#....####.#....#....#####"),
    #("F", "######....#....####.#....#....#...."),
    #("G", ".###.#...##....#.####...##...#.####"),
    #("H", "#...##...##...#######...##...##...#"),
    #("I", ".###...#....#....#....#....#...###."),
    #("J", "..###...#....#....#.#..#.#..#..##.."),
    #("K", "#...##..#.#.#..##...#.#..#..#.#...#"),
    #("L", "#....#....#....#....#....#....#####"),
    #("M", "#...###.###.#.##.#.##...##...##...#"),
    #("N", "#...##...###..##.#.##..###...##...#"),
    #("O", ".###.#...##...##...##...##...#.###."),
    #("P", "####.#...##...#####.#....#....#...."),
    #("Q", ".###.#...##...##...##.#.##..#..##.#"),
    #("R", "####.#...##...#####.#.#..#..#.#...#"),
    #("S", ".#####....#.....###.....#....#####."),
    #("T", "#####..#....#....#....#....#....#.."),
    #("U", "#...##...##...##...##...##...#.###."),
    #("V", "#...##...##...##...##...#.#.#...#.."),
    #("W", "#...##...##...##.#.##.#.##.#.#.#.#."),
    #("X", "#...##...#.#.#...#...#.#.#...##...#"),
    #("Y", "#...##...#.#.#...#....#....#....#.."),
    #("Z", "#####....#...#...#...#...#....#####"),
    #("0", ".###.#...##..###.#.###..##...#.###."),
    #("1", "..#...##....#....#....#....#...###."),
    #("2", ".###.#...#....#...#...#...#...#####"),
    #("3", "####.....#....#.###.....#....#####."),
    #("4", "...#...##..#.#.#..#.#####...#....#."),
    #("5", "######....####.....#....##...#.###."),
    #("6", ".###.#....#....####.#...##...#.###."),
    #("7", "#####....#...#...#...#....#....#..."),
    #("8", ".###.#...##...#.###.#...##...#.###."),
    #("9", ".###.#...##...#.####....#....#.###."),
    #(".", "..........................##...##.."),
    #(",", "....................##....#...#...."),
    #("!", "..#....#....#....#....#.........#.."),
    #("?", ".###.#...#....#...#...#.........#.."),
    #("-", "...............###................."),
    #("+", ".......#....#..#####..#....#......."),
    #("'", "..#....#...#......................."),
    #(":", "......##...##.........##...##......"),
    #("/", "....#....#...#...#...#...#....#...."),
    #(">", ".#.....#.....#.....#...#...#...#..."),
    #("_", "..............................#####"),
    #("$", "..#...####.#....###....#.####...#.."),
    #("%", "##...##..#...#...#...#...#..##...##"),
    #(" ", "..................................."),
  ]
  |> list.map(fn(entry) {
    let #(char, bits) = entry
    #(char, rows_of(bits))
  })
  |> dict.from_list
}

fn rows_of(bits: String) -> List(String) {
  count(7)
  |> list.map(fn(row) { string.slice(bits, row * 5, 5) })
}

// --- Drawing ----------------------------------------------------------------

/// The part of a picture shown, in the picture's units.
pub type View {
  View(x: Float, y: Float, w: Float, h: Float)
}

/// The view of a picture that covers an area of cells, cropped about `ax`, `ay` (0 to 1) to keep pixels square.
pub fn cover(
  picture: View,
  columns: Int,
  rows: Int,
  ax: Float,
  ay: Float,
) -> View {
  let target = int.to_float(columns) /. int.to_float(rows * 2)
  let aspect = picture.w /. picture.h
  case aspect >. target {
    True -> {
      let w = picture.h *. target
      View(picture.x +. { picture.w -. w } *. ax, picture.y, w, picture.h)
    }
    False -> {
      let h = picture.w /. target
      View(picture.x, picture.y +. { picture.h -. h } *. ay, picture.w, h)
    }
  }
}

/// The view of a picture that fits inside an area of cells, with room around it.
pub fn contain(picture: View, columns: Int, rows: Int) -> View {
  let target = int.to_float(columns) /. int.to_float(rows * 2)
  let aspect = picture.w /. picture.h
  case aspect >. target {
    True -> {
      let h = picture.w /. target
      View(picture.x, picture.y -. { h -. picture.h } /. 2.0, picture.w, h)
    }
    False -> {
      let w = picture.h *. target
      View(picture.x -. { w -. picture.w } /. 2.0, picture.y, w, picture.h)
    }
  }
}

/// Draw the view of a picture into an area of cells.
/// Pixels no shape covers keep the colour of the cell under them, `page` is the colour of a cell without one.
/// `grain` adds noise like the print of a risograph, from 0 to about 0.1.
pub fn draw(
  buffer: buffer.Buffer,
  area: geometry.Rect,
  shapes: List(Shape),
  view: View,
  page: Rgb,
  grain: Float,
) -> buffer.Buffer {
  let columns = int.to_float(area.size.width)
  let pixels = int.to_float(area.size.height * 2)
  let unit = view.w /. columns
  let sample = fn(i: Int, j: Int, under: Rgb) {
    let px = view.x +. { int.to_float(i) +. 0.5 } *. view.w /. columns
    let py = view.y +. { int.to_float(j) +. 0.5 } *. view.h /. pixels
    let painted =
      list.fold(shapes, under, fn(acc, shape) {
        shape(px, py, unit, Some(acc)) |> option.unwrap(acc)
      })
    case painted == under {
      True -> None
      False -> Some(noise(painted, i, j, grain))
    }
  }
  each(buffer, area, fn(i, j, existing) {
    let #(top_under, bottom_under) = halves(existing, page)
    case sample(i, j * 2, top_under), sample(i, j * 2 + 1, bottom_under) {
      None, None -> Error(Nil)
      top, bottom ->
        Ok(half_block(
          option.unwrap(top, top_under),
          option.unwrap(bottom, bottom_under),
        ))
    }
  })
}

/// Draw lettering with its top left at a cell, returning the buffer and the cells it is wide.
pub fn letters(
  buffer: buffer.Buffer,
  x: Int,
  y: Int,
  text: String,
  size: Int,
  fill: Fill,
  page: Rgb,
) -> buffer.Buffer {
  let w = text_width(text) * size
  let h = { 7 * size + 1 } / 2
  let area = geometry.rect_new(x, y, w, h)
  draw(
    buffer,
    area,
    [lettering(0.0, 0.0, int.to_float(size), text, fill)],
    View(0.0, 0.0, int.to_float(w), int.to_float(h * 2)),
    page,
    0.0,
  )
}

/// The colours of the top and bottom pixels of a cell.
pub fn halves(cell: buffer.Cell, page: Rgb) -> #(Rgb, Rgb) {
  let bg = from_color(cell.style.bg, page)
  let fg = from_color(cell.style.fg, bg)
  case cell.content {
    buffer.Content("▀", _) -> #(fg, bg)
    buffer.Content("▄", _) -> #(bg, fg)
    buffer.Content("█", _) -> #(fg, fg)
    _ -> #(bg, bg)
  }
}

pub fn half_block(top: Rgb, bottom: Rgb) -> buffer.Cell {
  case color(top) == color(bottom) {
    True ->
      buffer.Cell(
        buffer.Content(" ", 1),
        style.new(color(top), color(top), style.none()),
        "",
      )
    False ->
      buffer.Cell(
        buffer.Content("▀", 1),
        style.new(color(top), color(bottom), style.none()),
        "",
      )
  }
}

fn noise(c: Rgb, i: Int, j: Int, grain: Float) -> Rgb {
  case grain >. 0.0 {
    False -> c
    True -> {
      let n =
        sin(int.to_float(i) *. 12.9898 +. int.to_float(j) *. 78.233)
        *. 43_758.5453
      let n = { n -. float.floor(n) } *. 2.0 -. 1.0
      let d = n *. grain *. 255.0
      Rgb(c.r +. d, c.g +. d, c.b +. d)
    }
  }
}

/// Darken what is under a shape, wherever the shape is, like a soft shadow of it.
pub fn darken(shape: Shape, amount: Float) -> Shape {
  fn(px, py, unit, under) {
    case shape(px, py, unit, None), under {
      Some(_), Some(below) -> Some(shade(below, amount))
      _, _ -> under
    }
  }
}

/// The numbers from 0 up to, but not including, `n`.
pub fn count(n: Int) -> List(Int) {
  list.repeat(Nil, int.max(n, 0)) |> list.index_map(fn(_, i) { i })
}
