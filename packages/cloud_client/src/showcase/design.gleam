//// Ten designs drawn from one illustration: a wall of grainy gradient tiles built by small people.
////
//// Each design keeps the wall and grades its colours, so every palette comes from the picture.
//// They differ in the page around the wall, the chrome of the interface and where signing in happens.

import gleam/float
import gleam/int
import gleam/list
import showcase/canvas.{type Rgb, Hsl, hex}

pub type Border {
  Rounded
  Single
  Double
  Heavy
  /// Solid half block edges, like a tile.
  Solid
  /// No line, a filled panel with a shadow one cell down and right.
  Lifted
}

/// Where signing in and up happens on the home page.
pub type Login {
  /// A card in the middle of the page, over the wall.
  Centered
  TopLeft
  TopRight
  BottomLeft
  BottomRight
  /// A button that opens a dialog over a dimmed page.
  Modal
  /// A button that slides a panel in from the right.
  Drawer
  /// Part of the page, beside the headline.
  Inline
  /// One of the tiles of the wall.
  InTile
  /// A button that turns the command bar at the bottom into a prompt.
  CommandBar
  /// Written on the clipboard the mascot holds.
  Clipboard
  /// The signature line at the foot of a permission slip.
  Signature
  /// A button that drops a panel down from the top bar.
  Dropdown
  /// A column down the right of the page, always shown.
  Aside
  /// A bar under the headline that claims a handle.
  Handle
}

pub type Nav {
  TopBar
  LeftRail
  BottomBar
  /// A taller top bar with room for the pea.
  Masthead
}

pub type Design {
  Design(
    name: String,
    mood: String,
    guidelines: List(String),
    page: Rgb,
    ink: Rgb,
    muted: Rgb,
    line: Rgb,
    panel: Rgb,
    field: Rgb,
    accent: Rgb,
    accent2: Rgb,
    on_accent: Rgb,
    /// Colours of the illustration, graded for this design.
    grade: fn(Rgb) -> Rgb,
    grain: Float,
    border: Border,
    login: Login,
    nav: Nav,
    headline: List(String),
    /// The stops of the gradient the headline is filled with.
    headline_fill: List(Rgb),
    tagline: String,
  )
}

/// The light designs drawn from the EYG brand.
pub fn is_second(design: Design) -> Bool {
  case design.login {
    Clipboard | Signature | Dropdown | Aside | Handle -> True
    _ -> False
  }
}

pub fn is_dark(design: Design) -> Bool {
  canvas.luma(design.page) <. 0.4
}

// --- Grades -----------------------------------------------------------------

fn hue_toward(h: Float, target: Float, amount: Float) -> Float {
  let d = canvas.wrap_hue(target -. h +. 180.0) -. 180.0
  canvas.wrap_hue(h +. d *. amount)
}

fn graded(f: fn(canvas.Hsl) -> canvas.Hsl) -> fn(Rgb) -> Rgb {
  fn(c) { canvas.from_hsl(f(canvas.to_hsl(c))) }
}

fn nearest(h: Float, hues: List(Float)) -> Float {
  list.fold(hues, #(h, 999.0), fn(best, target) {
    let d = float.absolute_value(canvas.wrap_hue(target -. h +. 180.0) -. 180.0)
    case d <. best.1 {
      True -> #(target, d)
      False -> best
    }
  }).0
}

fn duotone(stops: List(Rgb)) -> fn(Rgb) -> Rgb {
  fn(c) { canvas.along(stops, float.clamp(canvas.luma(c) *. 1.15, 0.0, 1.0)) }
}

// --- The designs ------------------------------------------------------------

pub fn all() -> List(Design) {
  [
    gallery(),
    sunrise(),
    night_shift(),
    tidepool(),
    candy(),
    signal(),
    workshop(),
    aurora(),
    prism(),
    console(),
    greenhouse(),
    permission_slip(),
    switchboard(),
    rewind(),
    forever(),
  ]
}

/// The first designs, drawn from the illustration.
pub const first_series = 10

pub fn get(index: Int) -> Design {
  case list.drop(all(), index) {
    [design, ..] -> design
    [] -> gallery()
  }
}

pub fn count() -> Int {
  list.length(all())
}

fn gallery() {
  Design(
    name: "Gallery Wall",
    mood: "The illustration as it is, hung on a white wall.",
    guidelines: [
      "Colour lives in the art, the interface is ink on white.",
      "One accent, electric blue, for actions. Hot pink only to mark what is new.",
      "Rounded panels with room inside: two columns and one row of padding.",
      "Grain on every gradient so colour reads as printed, not flat.",
      "Sign in is the centre piece, a white card hung in the middle of the wall.",
    ],
    page: hex("#ffffff"),
    ink: hex("#1d1b26"),
    muted: hex("#6b6878"),
    line: hex("#dcd8e6"),
    panel: hex("#ffffff"),
    field: hex("#f3f1f8"),
    accent: hex("#3b2de8"),
    accent2: hex("#ee3f7e"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.03,
    border: Rounded,
    login: Centered,
    nav: TopBar,
    headline: ["CODE THAT KEEPS ON RUNNING"],
    headline_fill: [hex("#3b2de8"), hex("#d33fa0"), hex("#f7a733")],
    tagline: "Durable compute for EYG. Boxes keep your files, terminals keep your variables, nothing is lost on a restart.",
  )
}

fn sunrise() {
  Design(
    name: "Sunrise Studio",
    mood: "The warm half of the wall: coral, amber and peach on cream paper.",
    guidelines: [
      "Pull every hue toward orange, keep blues only as deep shadows.",
      "Cream page, brown ink. Never pure black or pure white.",
      "Heavy borders, like a printed poster frame.",
      "Sign in waits in the top right corner, where the eye ends a line.",
      "Big friendly words: short sentences, one idea each.",
    ],
    page: hex("#fff6ec"),
    ink: hex("#2b1a12"),
    muted: hex("#8a6a58"),
    line: hex("#e9cdb4"),
    panel: hex("#fffaf4"),
    field: hex("#fbe7d4"),
    accent: hex("#e8452a"),
    accent2: hex("#f7a733"),
    on_accent: hex("#fffaf4"),
    grade: graded(fn(c) {
      // Every hue squeezed into the warm quarter of the wheel, from rose to gold.
      Hsl(
        canvas.wrap_hue(332.0 +. c.h *. 0.22),
        float.min(1.0, c.s *. 1.05),
        0.22 +. c.l *. 0.8,
      )
    }),
    grain: 0.035,
    border: Heavy,
    login: TopRight,
    nav: TopBar,
    headline: ["GOOD MORNING,", "DURABLE CODE."],
    headline_fill: [hex("#e8452a"), hex("#f7a733")],
    tagline: "Start a terminal over coffee, close the laptop, and pick it up tomorrow exactly where you left it.",
  )
}

fn night_shift() {
  Design(
    name: "Night Shift",
    mood: "The wall after dark: deep indigo with neon cyan and pink.",
    guidelines: [
      "Deep indigo page, never black, so the tiles glow rather than float.",
      "Raise saturation, lower lightness: everything looks lit from inside.",
      "Cyan for actions, pink for alerts, no other accents.",
      "Double borders, like the frame of a lit sign.",
      "Sign in is a button that opens a dialog and dims the page behind it.",
    ],
    page: hex("#0d0b24"),
    ink: hex("#f3f0ff"),
    muted: hex("#938dbd"),
    line: hex("#332e63"),
    panel: hex("#15123a"),
    field: hex("#211d50"),
    accent: hex("#2be7f2"),
    accent2: hex("#ff4f9a"),
    on_accent: hex("#0d0b24"),
    grade: graded(fn(c) { Hsl(c.h, float.min(1.0, c.s *. 1.25), c.l *. 0.82) }),
    grain: 0.04,
    border: Double,
    login: Modal,
    nav: TopBar,
    headline: ["RUN ALL NIGHT."],
    headline_fill: [hex("#2be7f2"), hex("#a98cff"), hex("#ff4f9a")],
    tagline: "Schedules wake your code while you sleep. Every run is journaled, every effect replayable.",
  )
}

fn tidepool() {
  Design(
    name: "Tidepool",
    mood: "The cool half of the wall: teal, cyan and sea green on mint.",
    guidelines: [
      "Pull hues toward teal, calm the saturation a little.",
      "Mint page, deep sea ink. Panels are white, like foam.",
      "Rounded corners everywhere, nothing sharp.",
      "Sign in sits in the bottom left corner, anchored like a buoy.",
      "Motion words: flow, drift, resume.",
    ],
    page: hex("#effaf7"),
    ink: hex("#0b2a33"),
    muted: hex("#4f7480"),
    line: hex("#bfe3dc"),
    panel: hex("#ffffff"),
    field: hex("#e0f3ef"),
    accent: hex("#0f8f8c"),
    accent2: hex("#2e8cf2"),
    on_accent: hex("#ffffff"),
    grade: graded(fn(c) { Hsl(hue_toward(c.h, 182.0, 0.48), c.s *. 0.9, c.l) }),
    grain: 0.03,
    border: Rounded,
    login: BottomLeft,
    nav: TopBar,
    headline: ["CALM, DURABLE", "COMPUTE"],
    headline_fill: [hex("#0f8f8c"), hex("#2e8cf2")],
    tagline: "Your programs drift through restarts and deploys without losing a single variable.",
  )
}

fn candy() {
  Design(
    name: "Candy Floss",
    mood: "The pinks and lilacs of the wall, softened toward pastel.",
    guidelines: [
      "Mix a third of white into every colour, keep the pinks strongest.",
      "Blush page, plum ink, sky blue as the second accent.",
      "Rounded panels with a soft lifted shadow.",
      "Sign in is the first thing in the top left corner, where reading starts.",
      "Warm, playful copy. Exclamation marks allowed, one per page.",
    ],
    page: hex("#fff0f6"),
    ink: hex("#3a1838"),
    muted: hex("#9a6a94"),
    line: hex("#f2c9dd"),
    panel: hex("#ffffff"),
    field: hex("#fde3ef"),
    accent: hex("#d33fa0"),
    accent2: hex("#4fb4ee"),
    on_accent: hex("#ffffff"),
    grade: fn(c) {
      let c =
        canvas.from_hsl({
          let h = canvas.to_hsl(c)
          Hsl(hue_toward(h.h, 320.0, 0.22), h.s, h.l)
        })
      canvas.tint(c, 0.32)
    },
    grain: 0.025,
    border: Lifted,
    login: TopLeft,
    nav: TopBar,
    headline: ["SWEET LITTLE", "BOXES OF CODE!"],
    headline_fill: [hex("#d33fa0"), hex("#c774f2"), hex("#4fb4ee")],
    tagline: "Every box is a tiny versioned computer. Make one, clone one, share one.",
  )
}

fn signal() {
  Design(
    name: "Signal",
    mood: "The wall reduced to three printing inks: red, yellow and blue.",
    guidelines: [
      "Snap every hue to red, yellow or blue. Darks go to black.",
      "Black ink on white, black rules, no greys for structure.",
      "Square single borders. Headlines in capitals, stacked.",
      "Sign in is the last thing, bottom right, where the eye lands.",
      "Imperative copy: verbs first.",
    ],
    page: hex("#ffffff"),
    ink: hex("#111111"),
    muted: hex("#555555"),
    line: hex("#111111"),
    panel: hex("#ffffff"),
    field: hex("#f1f1f1"),
    accent: hex("#2340e8"),
    accent2: hex("#ea1530"),
    on_accent: hex("#ffffff"),
    grade: graded(fn(c) {
      case c.l <. 0.26, c.l >. 0.9 || c.s <. 0.12 {
        True, _ -> Hsl(0.0, 0.0, 0.07)
        _, True -> Hsl(0.0, 0.0, 0.97)
        _, _ -> {
          let h = nearest(c.h, [356.0, 48.0, 228.0])
          let l = case h == 48.0 {
            True -> 0.58
            False -> 0.5
          }
          Hsl(h, 0.88, l)
        }
      }
    }),
    grain: 0.02,
    border: Single,
    login: BottomRight,
    nav: TopBar,
    headline: ["RUN.", "RESUME.", "REPEAT."],
    headline_fill: [hex("#111111")],
    tagline: "Write it once. Run it forever. Stop it any time.",
  )
}

fn workshop() {
  Design(
    name: "Workshop",
    mood: "The people building the wall: ladders, hands and honest materials.",
    guidelines: [
      "Show the builders: the ladder and the people are always in frame.",
      "Paper page, olive and brick from the ladder and the climber.",
      "Desaturate the tiles a third, like painted plywood.",
      "Sign up is part of the page, fields beside the headline, no box.",
      "Navigation down the left, like tools on a pegboard.",
    ],
    page: hex("#f6f3ea"),
    ink: hex("#2a2a1c"),
    muted: hex("#77745e"),
    line: hex("#d8d1ba"),
    panel: hex("#fffdf6"),
    field: hex("#ebe5d2"),
    accent: hex("#4d5b1f"),
    accent2: hex("#d9532f"),
    on_accent: hex("#fffdf6"),
    grade: graded(fn(c) {
      Hsl(hue_toward(c.h, 35.0, 0.12), c.s *. 0.62, c.l *. 0.97 +. 0.02)
    }),
    grain: 0.04,
    border: Single,
    login: Inline,
    nav: LeftRail,
    headline: ["BUILD YOUR", "CLOUD, BOX", "BY BOX."],
    headline_fill: [hex("#2a2a1c")],
    tagline: "Boxes are versioned file systems. Terminals run code in them. Hands on, step by step.",
  )
}

fn aurora() {
  Design(
    name: "Aurora",
    mood: "The wall as northern lights: green to violet on a deep sea night.",
    guidelines: [
      "Map every hue into green, teal and violet.",
      "Deep sea page, mint ink, glows instead of borders where possible.",
      "Navigation is a quiet rail on the left.",
      "Sign in is a button that slides a panel in from the right edge.",
      "Long, slow sentences. Nothing shouts.",
    ],
    page: hex("#06161e"),
    ink: hex("#e8fff7"),
    muted: hex("#7fa8a6"),
    line: hex("#1b3c47"),
    panel: hex("#0b222c"),
    field: hex("#12313c"),
    accent: hex("#5de0a0"),
    accent2: hex("#a98cff"),
    on_accent: hex("#06161e"),
    grade: graded(fn(c) {
      Hsl(
        140.0 +. c.h /. 360.0 *. 150.0,
        float.min(1.0, c.s *. 1.1),
        c.l *. 0.86,
      )
    }),
    grain: 0.035,
    border: Rounded,
    login: Drawer,
    nav: LeftRail,
    headline: ["CODE THAT", "OUTLIVES", "THE NIGHT."],
    headline_fill: [hex("#5de0a0"), hex("#5ec8e0"), hex("#a98cff")],
    tagline: "Durable terminals keep their state across restarts, deploys and the long dark between them.",
  )
}

fn prism() {
  Design(
    name: "Prism",
    mood: "Every tile a pure hue, the whole spectrum on white.",
    guidelines: [
      "Snap hues to twelve steps of the colour wheel at full saturation.",
      "White page, black buttons, colour only in tiles.",
      "Solid tile edges instead of lines.",
      "Sign in is a tile of the wall itself, the white one in the middle.",
      "Every box in the app gets its own hue.",
    ],
    page: hex("#ffffff"),
    ink: hex("#141414"),
    muted: hex("#6d6d6d"),
    line: hex("#e4e4e4"),
    panel: hex("#ffffff"),
    field: hex("#f2f2f2"),
    accent: hex("#141414"),
    accent2: hex("#ff3d7f"),
    on_accent: hex("#ffffff"),
    grade: graded(fn(c) {
      let h = float.round(c.h /. 30.0) |> int.to_float
      Hsl(h *. 30.0, float.max(c.s, 0.88), float.clamp(c.l, 0.35, 0.68))
    }),
    grain: 0.025,
    border: Solid,
    login: InTile,
    nav: TopBar,
    headline: ["EVERY BOX, A COLOUR."],
    headline_fill: [
      hex("#ff3d3d"),
      hex("#ffb13d"),
      hex("#d6f03d"),
      hex("#3de08a"),
      hex("#3db8ff"),
      hex("#8a5bff"),
      hex("#ff3dc4"),
    ],
    tagline: "Make a box. It gets a colour, a history and a terminal. Make another.",
  )
}

fn console() {
  Design(
    name: "Console",
    mood: "The wall printed as a duotone, for people who live in the terminal.",
    guidelines: [
      "Map lightness to a plum, pink and cyan duotone.",
      "Dark plum page, everything keyboard first.",
      "A status line along the bottom carries navigation, like an editor.",
      "Sign in is a key: the status line becomes a prompt, one question at a time.",
      "Lower case copy, commands in backticks.",
    ],
    page: hex("#120c20"),
    ink: hex("#f2e9ff"),
    muted: hex("#8c7fb0"),
    line: hex("#2f2448"),
    panel: hex("#1a1230"),
    field: hex("#251a40"),
    accent: hex("#ff3fa4"),
    accent2: hex("#3cf2e8"),
    on_accent: hex("#120c20"),
    grade: duotone([
      hex("#1d1236"),
      hex("#6a1f7a"),
      hex("#ff3fa4"),
      hex("#3cf2e8"),
    ]),
    grain: 0.04,
    border: Single,
    login: CommandBar,
    nav: BottomBar,
    headline: ["> EYG CLOUD_"],
    headline_fill: [hex("#ff3fa4"), hex("#3cf2e8")],
    tagline: "durable terminals, versioned boxes, schedules and chats. all from the keyboard.",
  )
}

// --- Second series: light, from the EYG brand and its goals -------------------
//
// EYG is for predictable, useful and confident programs: every effect is known before a program runs,
// every program has a reference that never changes, and the person decides what code may do.
// These designs put that agency on the page. Colours are flat and crisp, there is no grain.

fn greenhouse() {
  Design(
    name: "Greenhouse",
    mood: "Penelopea, the EYG pea, checks every program before it runs.",
    guidelines: [
      "Green is the brand: leaf ink on a page with a breath of green, pea green for what is safe.",
      "The mascot is the guide. She holds the clipboard, so signing in happens on it.",
      "Show what a program will do before it does it, effects are listed like a checklist.",
      "Every effect has a choice beside it: pass, mock or deny.",
      "Tomato red only for a denial, never for decoration.",
    ],
    page: hex("#f3f9f0"),
    ink: hex("#0b3a2c"),
    muted: hex("#4b6a5d"),
    line: hex("#cfe2c9"),
    panel: hex("#ffffff"),
    field: hex("#e6f2e1"),
    accent: hex("#0d7a45"),
    accent2: hex("#e8492c"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.0,
    border: Rounded,
    login: Clipboard,
    nav: Masthead,
    headline: ["EAT YOUR", "GREENS."],
    headline_fill: [hex("#0b5e35"), hex("#16a34a"), hex("#6fcf3f")],
    tagline: "Know what your code will do before it runs. Then decide.",
  )
}

fn permission_slip() {
  Design(
    name: "Permission Slip",
    mood: "Agents ask, people sign. Every action arrives as a slip you can read.",
    guidelines: [
      "Paper white slips on a cool grey desk, ink blue for the hand that signs.",
      "An agent never acts on its own: its code, and every effect in it, is on the slip.",
      "Decisions are stamps, green to allow, violet to mock, red to refuse.",
      "Highlighter yellow marks what changed or needs a look, nothing else.",
      "Sign in is the signature line at the foot of the slip.",
    ],
    page: hex("#eef0f5"),
    ink: hex("#16171d"),
    muted: hex("#5a5e6d"),
    line: hex("#d7dbe5"),
    panel: hex("#ffffff"),
    field: hex("#f1f3f8"),
    accent: hex("#2335f0"),
    accent2: hex("#ffe14a"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.0,
    border: Single,
    login: Signature,
    nav: Masthead,
    headline: ["YOU SIGN.", "IT RUNS."],
    headline_fill: [hex("#16171d")],
    tagline: "Agents in EYG cloud act only by running code you can read. Nothing happens without your say.",
  )
}

fn switchboard() {
  Design(
    name: "Switchboard",
    mood: "A policy you can touch: one switch for every effect, wired into every agent.",
    guidelines: [
      "A light hardware panel, cool grey with machined edges.",
      "Each effect is a three way switch: pass, mock, deny. Its state is its colour.",
      "The policy is also code, shown beside the switches and kept in step.",
      "Signal orange for the one thing to press, cobalt for links.",
      "Sign in drops down from the top bar like a panel opening.",
    ],
    page: hex("#e8ecf1"),
    ink: hex("#10141c"),
    muted: hex("#4b5567"),
    line: hex("#bfc8d4"),
    panel: hex("#f8fafc"),
    field: hex("#dde3ea"),
    accent: hex("#b8390a"),
    accent2: hex("#1f5fff"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.0,
    border: Heavy,
    login: Dropdown,
    nav: Masthead,
    headline: ["YOUR RULES,", "WIRED IN."],
    headline_fill: [hex("#10141c")],
    tagline: "Set once what code may do. Every agent, terminal and schedule asks the same switches.",
  )
}

fn rewind() {
  Design(
    name: "Rewind",
    mood: "Time is the canvas: every run is recorded, replayed and undone.",
    guidelines: [
      "White page, a spectrum for time. Each revision is a coloured tile in a ribbon.",
      "Effects are recorded, so any run can be replayed exactly and checked.",
      "Restoring is always one step and never loses the present.",
      "Violet for actions, the spectrum only for time.",
      "Sign in sits in a column on the right, always shown, never in the way.",
    ],
    page: hex("#ffffff"),
    ink: hex("#0f1226"),
    muted: hex("#565c78"),
    line: hex("#e1e4ee"),
    panel: hex("#f6f7fb"),
    field: hex("#eef0f7"),
    accent: hex("#5b2cff"),
    accent2: hex("#ff3d7f"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.0,
    border: Rounded,
    login: Aside,
    nav: Masthead,
    headline: ["REWIND", "ANYTHING."],
    headline_fill: [
      hex("#5b2cff"),
      hex("#2f6bff"),
      hex("#08a9d6"),
      hex("#12b886"),
      hex("#f5b800"),
      hex("#ff7a2f"),
      hex("#ff3d7f"),
    ],
    tagline: "Every run in EYG cloud is a recording. Replay it, compare it, or go back to before it.",
  )
}

fn forever() {
  Design(
    name: "Forever",
    mood: "Code with a reference that never changes, so it keeps working.",
    guidelines: [
      "Every program has a content reference, drawn as a unique quilt square.",
      "Bright pastel squares from the EYG palette on a cool white page, ultramarine ink.",
      "Names are claimed by people: a handle signs what it publishes.",
      "Pinned references everywhere, so what ran yesterday runs the same today.",
      "Sign up is claiming a handle, in a bar under the headline.",
    ],
    page: hex("#f5f7fd"),
    ink: hex("#0c1533"),
    muted: hex("#535d7c"),
    line: hex("#d8deec"),
    panel: hex("#ffffff"),
    field: hex("#eaeef8"),
    accent: hex("#1d3df5"),
    accent2: hex("#ff4fa3"),
    on_accent: hex("#ffffff"),
    grade: fn(c) { c },
    grain: 0.0,
    border: Rounded,
    login: Handle,
    nav: Masthead,
    headline: ["WRITE IT ONCE.", "RUN IT FOREVER."],
    headline_fill: [hex("#1d3df5"), hex("#7b3cf0"), hex("#ff4fa3")],
    tagline: "EYG code is fetched by its content, not its location. A reference you use today means the same code in ten years.",
  )
}
