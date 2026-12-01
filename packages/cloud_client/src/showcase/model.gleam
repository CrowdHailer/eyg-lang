//// The state of the showcase: which design and page are shown, and the forms on them.

import gleam/option.{type Option, None}

pub type Page {
  Home
  Boxes
  Terminal
  Pricing
  Docs
}

pub const pages = [Home, Boxes, Terminal, Pricing, Docs]

pub fn page_name(page: Page) -> String {
  case page {
    Home -> "Home"
    Boxes -> "Boxes"
    Terminal -> "Terminal"
    Pricing -> "Pricing"
    Docs -> "Docs"
  }
}

pub fn page_key(page: Page) -> String {
  case page {
    Home -> "h"
    Boxes -> "b"
    Terminal -> "t"
    Pricing -> "p"
    Docs -> "d"
  }
}

pub fn page_slug(page: Page) -> String {
  case page {
    Home -> "home"
    Boxes -> "boxes"
    Terminal -> "terminal"
    Pricing -> "pricing"
    Docs -> "docs"
  }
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
  )
}

/// The fields of the form, in the order tab moves through them.
pub fn form_order(mode: Mode) -> List(Focus) {
  case mode {
    SignIn -> [Email, Password, Submit, Switch]
    SignUp -> [Email, Password, Organisation, Submit, Switch]
  }
}
