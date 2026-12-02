//// The state of the showcase: which design and page are shown, and the forms on them.

import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None}

pub type Page {
  Home
  Boxes
  Terminal
  Pricing
  Docs
  /// What a program will do, found before it runs.
  Inspect
  /// Requests from agents waiting for a person to decide.
  Approvals
  /// Every effect that has happened, and who allowed it.
  Records
  /// The standing rules for every effect.
  Policy
  /// The history of a box, each revision can be replayed or restored.
  Timeline
  /// A published package and its versions.
  Package
}

pub const pages = [Home, Boxes, Terminal, Pricing, Docs]

pub const every_page = [
  Home,
  Boxes,
  Terminal,
  Pricing,
  Docs,
  Inspect,
  Approvals,
  Records,
  Policy,
  Timeline,
  Package,
]

/// The pages a design has, the first ten designs share the same five.
pub fn pages_for(design: Int) -> List(Page) {
  case design {
    10 -> [Home, Inspect, Docs]
    11 -> [Home, Approvals, Records]
    12 -> [Home, Policy, Terminal]
    13 -> [Home, Timeline, Boxes]
    14 -> [Home, Package, Docs]
    _ -> pages
  }
}

pub fn page_name(page: Page) -> String {
  case page {
    Home -> "Home"
    Boxes -> "Boxes"
    Terminal -> "Terminal"
    Pricing -> "Pricing"
    Docs -> "Docs"
    Inspect -> "Inspect"
    Approvals -> "Approvals"
    Records -> "Records"
    Policy -> "Policy"
    Timeline -> "Timeline"
    Package -> "Packages"
  }
}

pub fn page_key(page: Page) -> String {
  case page {
    Home -> "h"
    Boxes -> "b"
    Terminal -> "t"
    Pricing -> "p"
    Docs -> "d"
    Inspect -> "i"
    Approvals -> "a"
    Records -> "r"
    Policy -> "p"
    Timeline -> "t"
    Package -> "@"
  }
}

pub fn page_slug(page: Page) -> String {
  case page {
    Home -> "home"
    Boxes -> "boxes"
    Terminal -> "terminal"
    Pricing -> "pricing"
    Docs -> "docs"
    Inspect -> "inspect"
    Approvals -> "approvals"
    Records -> "records"
    Policy -> "policy"
    Timeline -> "timeline"
    Package -> "packages"
  }
}

/// What happens when a program performs an effect.
pub type Rule {
  /// The effect happens.
  Pass
  /// The program gets a made up reply and nothing happens.
  Mock
  /// The program stops before the effect happens.
  Deny
}

pub fn rule_name(rule: Rule) -> String {
  case rule {
    Pass -> "Pass"
    Mock -> "Mock"
    Deny -> "Deny"
  }
}

/// Effects that can fail, a program is given an error when one is denied.
/// The rest only observe the world, they can pass or be mocked.
pub const fallible = [
  "ReadFile", "WriteFile", "DeleteFile", "AppendFile", "MakeDirectory",
  "ReadDirectory", "Fetch", "Env",
]

pub fn next_rule(label: String, rule: Rule) -> Rule {
  case rule, list.contains(fallible, label) {
    Pass, _ -> Mock
    Mock, True -> Deny
    Mock, False -> Pass
    Deny, _ -> Pass
  }
}

pub fn rule_of(model: Model, label: String) -> Rule {
  case dict.get(model.rules, label) {
    Ok(rule) -> rule
    Error(Nil) ->
      case list.contains(fallible, label) {
        True -> Deny
        False -> Pass
      }
  }
}

/// What a person decided about a request from an agent.
pub type Decision {
  Once
  Always
  Mocked
  Refused
}

pub type Mode {
  SignIn
  SignUp
}

/// What has the keyboard.
pub type Focus {
  Email
  Password
  Organisation
  Submit
  Switch
  Draft
  /// The program being inspected.
  Program
}

/// What a click or key does.
pub type Action {
  Go(Page)
  /// Show the sign in or sign up form, opening it if it is behind a button.
  Auth(Mode)
  CloseAuth
  Focus(Focus)
  SubmitAuth
  SignOut
  Select(Int)
  Yearly(Bool)
  Design(Int)
  Run
  /// Change the rule for an effect.
  SetRule(String, Rule)
  CycleRule(String)
  Decide(Int, Decision)
  /// Replace the inspected program with an example.
  Example(Int)
  /// Run the inspected program under the rules.
  Try
}

pub type Line {
  Line(code: String, result: String, ok: Bool)
}

pub type Model {
  Model(
    design: Int,
    page: Page,
    /// The form is open, for designs where it is behind a button.
    open: Bool,
    mode: Mode,
    email: String,
    password: String,
    organisation: String,
    focus: Option(Focus),
    problem: Option(String),
    user: Option(#(String, String)),
    selected: Int,
    yearly: Bool,
    draft: String,
    transcript: List(Line),
    program: String,
    rules: Dict(String, Rule),
    decisions: Dict(Int, Decision),
    tried: Bool,
  )
}

pub fn init(design: Int, page: Page) -> Model {
  Model(
    design:,
    page:,
    open: False,
    mode: SignIn,
    email: "",
    password: "",
    organisation: "",
    focus: None,
    problem: None,
    user: None,
    selected: 0,
    yearly: False,
    draft: "",
    transcript: [],
    program: example_programs |> first_program,
    rules: dict.from_list([
      #("StandardOut", Pass),
      #("Now", Pass),
      #("Random", Pass),
      #("ReadFile", Pass),
      #("WriteFile", Mock),
      #("Fetch", Mock),
      #("Env", Deny),
      #("AppendFile", Pass),
      #("ReadDirectory", Pass),
      #("DeleteFile", Mock),
    ]),
    decisions: dict.new(),
    tried: False,
  )
}

/// Programs to inspect, each shows something about effects.
pub const example_programs = [
  #(
    "notes",
    "let read = perform ReadFile({path: \"notes/today.md\", offset: 0, limit: 100000})
let notes = match read {
  Ok(bytes) -> { bytes }
  Error(_) -> { !string_to_binary(\"\") }
}
let saved = perform WriteFile({path: \"notes/archive.md\", contents: notes})
let _ = perform StandardOut(\"archived today's notes\")
saved",
  ),
  #(
    "dice",
    "let roll = (sides) -> { !int_add(perform Random(sides), 1) }
let first = roll(6)
let second = roll(6)
let _ = perform StandardOut(!int_to_string(!int_add(first, second)))
{first: first, second: second}",
  ),
  #(
    "token",
    "let token = match perform Env(\"GITHUB_TOKEN\") {
  Some(value) -> { value }
  None(_) -> { \"\" }
}
let _ = perform StandardOut(\"token ready\")
!string_length(token)",
  ),
  #(
    "pure",
    "let double = (x) -> { !int_multiply(x, 2) }
!list_fold([1, 2, 3, 4], 0, (x, total) -> { !int_add(total, double(x)) })",
  ),
]

fn first_program(examples: List(#(String, String))) -> String {
  case examples {
    [#(_, code), ..] -> code
    [] -> ""
  }
}

/// The fields of the form, in the order tab moves through them.
pub fn form_order(mode: Mode) -> List(Focus) {
  case mode {
    SignIn -> [Email, Password, Submit, Switch]
    SignUp -> [Email, Password, Organisation, Submit, Switch]
  }
}
