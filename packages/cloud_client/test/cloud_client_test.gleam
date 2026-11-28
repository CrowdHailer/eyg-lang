import cloud_client
import cloud_client/api
import cloud_client/draft
import cloud_client/state.{Model}
import etui/widgets/input
import gleam/option.{None, Some}
import gleeunit

pub fn main() -> Nil {
  gleeunit.main()
}

fn model(screen) {
  Model(
    token: "token",
    me: None,
    size: #(100, 30),
    screen:,
    back: [],
    status: state.Quiet,
    prompt: None,
    unsubscribe: fn() { Nil },
  )
}

fn press(model, keys) {
  case keys {
    [] -> model
    [key, ..keys] -> {
      let #(model, _) = cloud_client.update(model, state.Key(key))
      press(model, keys)
    }
  }
}

fn sign_in() {
  state.SignIn(
    input.state_new(),
    input.state_new(),
    input.state_new(),
    0,
    False,
  )
}

pub fn switch_to_making_an_account_test() {
  let assert state.SignIn(field: 2, signing_up: False, ..) =
    press(model(sign_in()), ["tab", "tab"]).screen
  let assert state.SignIn(field: 0, signing_up: True, email:, ..) =
    press(model(sign_in()), ["tab", "tab", "enter", "a", "@"]).screen
  assert "a@" == email.value
  // Making an account has a field for the organisation's name.
  let assert state.SignIn(field: 3, ..) =
    press(model(sign_in()), ["tab", "tab", "enter", "tab", "tab", "tab"]).screen
}

fn files() {
  let box = api.Box("box", Some("home"), 1, "root")
  let entries = [
    api.Entry("lib", True, 0),
    api.Entry("notes", True, 0),
    api.Entry("main.eyg", False, 10),
    api.Entry("readme.md", False, 20),
  ]
  model(state.Files(box, "/", entries, 0, None))
}

pub fn move_through_files_test() {
  let assert state.Files(selected: 1, ..) = press(files(), ["j"]).screen
  let assert state.Files(selected: 3, ..) = press(files(), ["G"]).screen
  let assert state.Files(selected: 0, ..) = press(files(), ["G", "g"]).screen
  let assert state.Files(selected: 0, ..) = press(files(), ["k"]).screen
  // A letter jumps to the next entry that starts with it.
  let assert state.Files(selected: 2, ..) = press(files(), ["m"]).screen
  let assert state.Files(selected: 3, ..) = press(files(), ["r"]).screen
  // Opening an entry reads it.
  let assert state.Working("Reading /lib") = press(files(), ["enter"]).status
  let assert state.Working("Reading /main.eyg") =
    press(files(), ["m", "l"]).status
}

pub fn recall_earlier_code_test() {
  let terminal =
    state.Terminal(
      terminal: api.Terminal("terminal", "box"),
      place: "home",
      turns: [
        api.Turn(draft.Code("let x = 1"), Some(api.Ended([], Ok("")))),
        api.Turn(draft.Code("x"), Some(api.Ended([], Ok("1")))),
      ],
      draft: draft.program(),
      running: False,
      scroll: 0,
      recalled: None,
    )
  let assert state.Terminal(draft: recalled, recalled: Some(1), ..) =
    press(model(terminal), ["up"]).screen
  assert draft.recall(draft.program(), draft.Code("x")) == recalled
  let assert state.Terminal(recalled: Some(2), ..) =
    press(model(terminal), ["up", "up", "up"]).screen
}
