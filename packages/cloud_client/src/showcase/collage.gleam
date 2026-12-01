//// The wall of colour: grainy gradient tiles, some with cut edges, built by a few small people.
////
//// The picture is 1500 by 1150 units, the colours are those of the illustration it is drawn after.
//// A design grades every colour, so each design is the same wall in its own light.
//// The white mark at its centre is the name EYG.

import gleam/int
import gleam/list
import showcase/canvas.{
  type Fill, type Rgb, type Shape, Edges, View, bar, darken, disc, flat, glow,
  hex, lettering, linear, orb, rect, ring, shadow, straight, tile,
}

pub const bounds = View(0.0, 0.0, 1500.0, 1150.0)

/// Where on the wall to look, each in the picture's units.
pub const whole = View(150.0, -10.0, 1360.0, 1165.0)

pub const sunset_corner = View(860.0, 170.0, 640.0, 570.0)

pub const workshop = View(160.0, 230.0, 640.0, 920.0)

pub const centre = View(500.0, 120.0, 700.0, 640.0)

pub const ground = View(300.0, 650.0, 1200.0, 500.0)

/// The colours of the wall, as picked from the illustration.
pub type Swatch {
  Swatch(name: String, hex: String)
}

pub const swatches = [
  Swatch("indigo night", "#3d2fb0"),
  Swatch("electric", "#3b2de8"),
  Swatch("magenta", "#d33fa0"),
  Swatch("hot pink", "#ee3f7e"),
  Swatch("coral", "#f4512a"),
  Swatch("amber", "#f7a733"),
  Swatch("lime", "#e9f53c"),
  Swatch("leaf", "#5db352"),
  Swatch("teal", "#1c9c9a"),
  Swatch("cyan", "#2be7f2"),
  Swatch("sky", "#6ec7f6"),
  Swatch("lilac", "#c774f2"),
  Swatch("peach", "#f3b2a5"),
  Swatch("crimson", "#ea1530"),
]

fn c(code: String, grade: fn(Rgb) -> Rgb) -> Rgb {
  grade(hex(code))
}

fn g(stops: List(String), angle: Float, grade) -> Fill {
  linear(list.map(stops, fn(s) { c(s, grade) }), angle)
}

fn lit(fill: Fill, x, y, r, code, strength, grade) -> Fill {
  glow(fill, x, y, r, c(code, grade), strength)
}

const lr = Edges(True, False, True, False)

const left = Edges(True, False, False, False)

const right = Edges(False, False, True, False)

const below = Edges(False, False, False, True)

/// The tiles of the wall, back to front.
pub fn tiles(grade: fn(Rgb) -> Rgb) -> List(Shape) {
  let t = fn(x, y, w, h, fill, edges, top, bottom) {
    tile(x:, y:, w:, h:, fill:, edges:, top:, bottom:)
  }
  [
    // teal and green, behind the indigo
    t(
      516.0,
      185.0,
      125.0,
      150.0,
      g(["#167c99", "#25a88a", "#5acb4f"], 25.0, grade),
      straight,
      0.0,
      0.0,
    ),
    // small teal tile at the top with cut sides
    t(
      560.0,
      0.0,
      120.0,
      105.0,
      g(["#6fe3da", "#4cc9c6"], 0.0, grade)
        |> lit(0.5, 0.5, 0.6, "#a5f5ea", 0.5, grade),
      lr,
      10.0,
      10.0,
    ),
    // coral band with a yellow stripe
    t(
      750.0,
      42.0,
      188.0,
      74.0,
      g(["#f7708a", "#f2456b", "#f7708a"], 0.0, grade),
      below,
      0.0,
      0.0,
    ),
    rect(750.0, 68.0, 188.0, 8.0, c("#f7d84a", grade)),
    // blue with a dark orb
    t(
      985.0,
      74.0,
      110.0,
      115.0,
      g(["#2c7bd6", "#3c8ee6"], 0.0, grade)
        |> lit(0.5, 0.5, 0.45, "#53c3a0", 0.7, grade),
      straight,
      0.0,
      0.0,
    ),
    orb(1040.0, 130.0, 17.0, g(["#3a3f9a", "#141850"], 30.0, grade), 1.8),
    // the tall indigo with two lights
    t(
      635.0,
      133.0,
      265.0,
      270.0,
      g(["#4535c0", "#2d2a78", "#27265e"], 10.0, grade)
        |> lit(0.3, 0.2, 0.5, "#5a48d8", 0.4, grade),
      straight,
      24.0,
      0.0,
    ),
    orb(685.0, 243.0, 6.0, flat(c("#fbffc8", grade)), 3.0),
    orb(778.0, 192.0, 6.0, flat(c("#fbffc8", grade)), 3.0),
    // peach to blue with a cut right side
    t(
      1130.0,
      186.0,
      160.0,
      245.0,
      g(["#f3b2a5", "#c08fd0", "#3b55e8", "#2e47d9"], 0.0, grade),
      right,
      0.0,
      0.0,
    ),
    rect(1156.0, 225.0, 7.0, 7.0, c("#e8323a", grade)),
    rect(1238.0, 258.0, 7.0, 7.0, c("#e8323a", grade)),
    // sunset, magenta to amber
    t(
      876.0,
      186.0,
      255.0,
      245.0,
      g(["#c23cc7", "#f2a03a", "#f7c33e"], 45.0, grade)
        |> lit(0.45, 0.65, 0.5, "#ffb347", 0.5, grade),
      straight,
      0.0,
      0.0,
    ),
    ..list.flatten([
      dots(grade),
      [
        // pink to lilac
        t(
          375.0,
          335.0,
          260.0,
          330.0,
          g(["#f04c84", "#d86bd8", "#c774f2"], 30.0, grade),
          straight,
          0.0,
          0.0,
        ),
        orb(533.0, 440.0, 8.0, g(["#f3c07a", "#c07a3a"], 30.0, grade), 1.6),
        orb(455.0, 550.0, 8.0, g(["#f3c07a", "#c07a3a"], 30.0, grade), 1.6),
        // the tile being lifted into place
        t(
          335.0,
          250.0,
          150.0,
          145.0,
          g(["#f7a93a", "#e9b13e", "#8a6be0", "#2a47e8"], 90.0, grade),
          lr,
          0.0,
          0.0,
        ),
        // electric blue in the middle
        t(
          635.0,
          388.0,
          241.0,
          345.0,
          g(["#3b2de8", "#4b3ad6", "#6a4fd0"], 0.0, grade)
            |> lit(0.8, 0.5, 0.8, "#8c7bff", 0.6, grade),
          straight,
          18.0,
          0.0,
        ),
        // pink to orange
        t(
          876.0,
          430.0,
          327.0,
          300.0,
          g(["#ee3f7e", "#f2694f", "#f7a733"], 60.0, grade),
          straight,
          0.0,
          0.0,
        ),
        // magenta to teal with four moons
        t(
          1203.0,
          430.0,
          290.0,
          300.0,
          g(["#d8338c", "#9b3aa0", "#1c9c9a", "#137e86"], 90.0, grade)
            |> lit(0.7, 0.5, 0.35, "#0f6f78", 0.6, grade),
          straight,
          0.0,
          0.0,
        ),
        moon(1262.0, 470.0, grade),
        moon(1340.0, 515.0, grade),
        moon(1402.0, 582.0, grade),
        moon(1433.0, 672.0, grade),
        // flame with a cut left side
        t(
          350.0,
          692.0,
          140.0,
          215.0,
          g(["#f4512a", "#d8364e", "#5a3fd8", "#3550e6"], 0.0, grade),
          left,
          0.0,
          0.0,
        ),
        // sky to pink, with a sun
        t(
          487.0,
          663.0,
          270.0,
          287.0,
          g(["#6ec7f6", "#9fa8f2", "#e978d8", "#f55fb5"], 0.0, grade)
            |> lit(0.08, 0.55, 0.16, "#f7a040", 0.8, grade)
            |> lit(0.22, 0.78, 0.14, "#f7a040", 0.7, grade),
          straight,
          0.0,
          0.0,
        ),
        disc(550.0, 738.0, 37.0, c("#3d6fd6", grade)),
        ..list.append(sun(550.0, 738.0, grade), [
          // blue to lilac
          t(
            876.0,
            730.0,
            229.0,
            160.0,
            g(["#2e8cf2", "#7fa2f2", "#c8a2f2"], 0.0, grade),
            straight,
            0.0,
            0.0,
          ),
          // blue to green on the right
          t(
            1275.0,
            730.0,
            100.0,
            120.0,
            g(["#2340c0", "#18b98a"], 0.0, grade),
            straight,
            0.0,
            0.0,
          ),
          // dark with a green arch that glows
          t(
            1105.0,
            730.0,
            172.0,
            270.0,
            g(["#0e5c5a", "#103f66"], 0.0, grade),
            straight,
            0.0,
            0.0,
          ),
          t(
            1108.0,
            752.0,
            166.0,
            248.0,
            g(["#5db352", "#4aa046"], 0.0, grade)
              |> lit(0.55, 0.6, 0.6, "#e4f570", 0.95, grade),
            straight,
            83.0,
            0.0,
          ),
          // lime to blue
          t(
            640.0,
            733.0,
            240.0,
            265.0,
            g(["#e9f53c", "#b9e85a", "#5db2f0", "#3e86ee"], 30.0, grade)
              |> lit(0.18, 0.18, 0.12, "#fffbe0", 0.8, grade)
              |> lit(0.33, 0.56, 0.13, "#fffbe0", 0.8, grade)
              |> lit(0.75, 0.82, 0.1, "#fffbe0", 0.6, grade),
            straight,
            0.0,
            0.0,
          ),
          // cyan to deep blue
          t(
            930.0,
            885.0,
            205.0,
            205.0,
            g(["#2be7f2", "#139bc2", "#0d5c8c"], 45.0, grade),
            straight,
            0.0,
            0.0,
          ),
          // red to maroon
          t(
            560.0,
            950.0,
            200.0,
            135.0,
            g(["#ea1530", "#c3123a", "#7c1238"], 0.0, grade),
            straight,
            0.0,
            0.0,
          ),
          // navy to violet with steps
          t(
            310.0,
            950.0,
            252.0,
            195.0,
            g(["#0d3ba8", "#5a47b8", "#b65ed8", "#c460d8"], 0.0, grade),
            straight,
            0.0,
            0.0,
          ),
          ..list.append(steps(grade), [
            // the pedestal with a ring
            t(
              1336.0,
              993.0,
              157.0,
              150.0,
              g(["#b03aa8", "#d8358a", "#e85a5a"], 45.0, grade)
                |> lit(0.65, 0.4, 0.4, "#f59b5a", 0.6, grade),
              straight,
              0.0,
              0.0,
            ),
            disc(1440.0, 1050.0, 24.0, c("#5a4fe8", grade)),
            ring(1440.0, 1050.0, 27.0, 9.0, c("#f8a8f0", grade)),
          ])
        ])
      ],
    ])
  ]
}

fn dots(grade) {
  [#(906.0, 197.0), #(983.0, 234.0), #(1047.0, 290.0), #(1094.0, 362.0)]
  |> list.map(fn(p) {
    orb(p.0, p.1, 9.0, g(["#7fb0ff", "#3e74e8"], 30.0, grade), 1.5)
  })
}

fn moon(x, y, grade) {
  orb(
    x,
    y,
    18.0,
    g(["#d9e874", "#b8c86a", "#8a3fc8", "#6a2eb0"], 45.0, grade),
    1.0,
  )
}

fn sun(x, y, grade) {
  let white = c("#ffffff", grade)
  [
    disc(x, y, 10.0, white),
    ..canvas.count(12)
    |> list.map(fn(i) {
      let a = 3.14159 *. 2.0 *. int.to_float(i) /. 12.0
      bar(
        x,
        y,
        x +. 27.0 *. canvas.cos(a),
        y +. 27.0 *. canvas.sin(a),
        3.0,
        white,
      )
    })
  ]
}

fn steps(grade) {
  let pink = c("#e8218f", grade)
  [
    rect(355.0, 950.0, 20.0, 16.0, pink),
    rect(364.0, 977.0, 20.0, 20.0, pink),
    rect(384.0, 1006.0, 20.0, 22.0, pink),
    rect(408.0, 1032.0, 20.0, 34.0, pink),
    rect(430.0, 1066.0, 20.0, 40.0, pink),
    rect(452.0, 1106.0, 20.0, 39.0, pink),
  ]
}

/// The name in the middle of the wall, white with a soft shadow.
pub fn mark(color: Rgb) -> List(Shape) {
  let size = 30.0
  let x = 1010.0 -. 17.0 *. size /. 2.0
  let y = 470.0
  [
    darken(lettering(x +. 8.0, y +. 10.0, size, "EYG", flat(color)), 0.18),
    lettering(x, y, size, "EYG", flat(color)),
  ]
}

/// The people building the wall and the ladder one stands on.
pub fn people(grade: fn(Rgb) -> Rgb) -> List(Shape) {
  let skin = c("#b86a50", grade)
  let hair = c("#3b2421", grade)
  let rail = c("#4d5b1f", grade)
  let rung = c("#262b12", grade)
  let rungs =
    canvas.count(10)
    |> list.map(fn(k) {
      let t = int.to_float(k) /. 10.0 +. 0.05
      let y = 1145.0 -. t *. 520.0
      bar(182.0 +. t *. 114.0, y, 247.0 +. t *. 112.0, y, 6.0, rung)
    })
  list.flatten([
    [
      bar(182.0, 1145.0, 296.0, 625.0, 7.0, rail),
      bar(247.0, 1145.0, 359.0, 625.0, 7.0, rail),
      bar(359.0, 625.0, 430.0, 950.0, 6.0, rail),
    ],
    rungs,
    // on the ladder, lifting a tile
    [
      bar(310.0, 470.0, 306.0, 610.0, 18.0, c("#e2553a", grade)),
      bar(332.0, 470.0, 338.0, 610.0, 18.0, c("#e2553a", grade)),
      bar(320.0, 392.0, 322.0, 470.0, 40.0, c("#c8392a", grade)),
      bar(330.0, 395.0, 372.0, 352.0, 12.0, c("#c8392a", grade)),
      bar(338.0, 402.0, 386.0, 366.0, 12.0, c("#2f8f8a", grade)),
      disc(321.0, 366.0, 16.0, hair),
      disc(327.0, 374.0, 9.0, skin),
      bar(296.0, 616.0, 352.0, 619.0, 8.0, rung),
    ],
    // reaching into the middle
    [
      bar(552.0, 600.0, 560.0, 665.0, 42.0, c("#3c3c46", grade)),
      bar(570.0, 610.0, 645.0, 605.0, 12.0, c("#4a5ac8", grade)),
      disc(651.0, 605.0, 7.0, c("#e2553a", grade)),
      disc(553.0, 575.0, 14.0, hair),
      disc(560.0, 580.0, 8.0, skin),
    ],
    // pushing a tile up from below
    [
      bar(902.0, 990.0, 898.0, 1132.0, 18.0, c("#3a3a42", grade)),
      bar(922.0, 990.0, 925.0, 1132.0, 18.0, c("#3a3a42", grade)),
      bar(913.0, 892.0, 915.0, 990.0, 46.0, c("#7e7d2e", grade)),
      bar(898.0, 898.0, 850.0, 842.0, 12.0, c("#7e7d2e", grade)),
      disc(846.0, 836.0, 7.0, skin),
      disc(918.0, 868.0, 15.0, hair),
      disc(912.0, 874.0, 8.0, skin),
      bar(882.0, 1136.0, 930.0, 1138.0, 7.0, rung),
    ],
    // on the pedestal, reaching up
    [
      bar(1418.0, 835.0, 1414.0, 985.0, 16.0, c("#2f4fa8", grade)),
      bar(1437.0, 835.0, 1442.0, 985.0, 16.0, c("#2f4fa8", grade)),
      bar(1425.0, 772.0, 1427.0, 835.0, 36.0, c("#e2338a", grade)),
      bar(1418.0, 778.0, 1360.0, 735.0, 11.0, c("#e2338a", grade)),
      bar(1432.0, 775.0, 1400.0, 735.0, 11.0, c("#e2338a", grade)),
      disc(1432.0, 752.0, 14.0, hair),
      disc(1443.0, 737.0, 8.0, hair),
      disc(1426.0, 757.0, 8.0, skin),
      bar(1405.0, 990.0, 1452.0, 990.0, 6.0, rung),
    ],
  ])
}

/// The whole wall: a shadow on the ground, the tiles, the name if it is shown and the people.
pub fn scene(
  grade grade: fn(Rgb) -> Rgb,
  mark_color mark_color: Rgb,
  ground_color ground_color: Rgb,
  with_mark with_mark: Bool,
) -> List(Shape) {
  list.flatten([
    [shadow(900.0, 1148.0, 720.0, 14.0, ground_color, 0.5)],
    tiles(grade),
    case with_mark {
      True -> mark(mark_color)
      False -> []
    },
    people(grade),
  ])
}
