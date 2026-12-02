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
    session: api.Session("token", "member@example.test", "organisation"),
    names: None,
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
  state.SignIn(input.state_new(), input.state_new(), 0, False)
}

pub fn switch_to_making_an_account_test() {
  let assert state.SignIn(field: 2, signing_up: False, ..) =
    press(model(sign_in()), ["tab", "tab"]).screen
  let assert state.SignIn(field: 0, signing_up: True, email:, ..) =
    press(model(sign_in()), ["tab", "tab", "enter", "a", "@"]).screen
  assert "a@" == email.value
}

// A reply sent before signing out arrives after it and leaves the form as it is.
pub fn keep_the_sign_in_form_after_a_late_reply_test() {
  let typed = press(model(sign_in()), ["a", "@"])
  let #(after, _) =
    cloud_client.update(typed, state.BoxesListed(Error(api.SignedOut)))
  let assert state.SignIn(email:, ..) = after.screen
  assert "a@" == email.value
  // The reply to signing in is refused when the password is wrong.
  let #(after, _) =
    cloud_client.update(typed, state.SignedIn(Error(api.SignedOut)))
  let assert state.SignIn(email:, ..) = after.screen
  assert "a@" == email.value
  assert state.Problem("The email or password is not valid") == after.status
  let #(after, _) =
    cloud_client.update(
      model(state.Boxes([], 0)),
      state.BoxesListed(Error(api.SignedOut)),
    )
  let assert state.SignIn(..) = after.screen
}

// A new box is named after the names as they were last listed, wherever it is made from.
pub fn keep_the_version_of_the_names_test() {
  let home = api.Box("box", Some("home"), 1, "root")
  let listed = state.BoxesListed(Ok(api.Named([home], Some(7))))
  let #(after, _) = cloud_client.update(model(state.Boxes([], 0)), listed)
  assert Some(7) == after.names
  assert state.Boxes([home], 0) == after.screen
  let #(after, _) = cloud_client.update(model(state.Recent([], 0)), listed)
  assert Some(7) == after.names
  assert state.Recent([], 0) == after.screen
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

// Going up selects the directory that was left.
pub fn go_up_to_the_directory_left_test() {
  let box = api.Box("box", Some("home"), 1, "root")
  let inside = model(state.Files(box, "/notes/2026", [], 0, None))
  let read = fn(model, path) {
    let #(model, _) =
      cloud_client.update(
        model,
        state.DirectoryRead(path, Ok(#("root", files_in_root()))),
      )
    model.screen
  }
  let assert state.Files(path: "/", selected: 1, ..) = read(inside, "/")
  let assert state.Files(selected: 0, ..) =
    read(model(state.Files(box, "/lib", [], 0, None)), "/")
  let assert state.Files(selected: 0, ..) = read(files(), "/")
}

fn files_in_root() {
  [
    api.Entry("lib", True, 0),
    api.Entry("notes", True, 0),
    api.Entry("main.eyg", False, 10),
  ]
}

fn ran(code, value) {
  api.Turn(draft.Code(code), Some(api.Ended([], Ok(value))))
}

fn terminal(turns, running) {
  state.Terminal(
    terminal: api.Terminal("terminal", "box"),
    place: "home",
    turns:,
    draft: draft.program(),
    running:,
    scroll: 0,
    recalled: None,
  )
}

// A read of the journal that started before the result came back is dropped.
pub fn keep_a_result_over_an_earlier_read_test() {
  let finished = model(terminal([ran("1", "1")], False))
  let read = [api.Turn(draft.Code("1"), None)]
  let #(after, _) =
    cloud_client.update(finished, state.TurnsRead("terminal", Ok(read)))
  let assert state.Terminal(running: False, turns: [turn], ..) = after.screen
  assert ran("1", "1") == turn
  let #(after, _) =
    cloud_client.update(
      finished,
      state.TurnsRead(
        "terminal",
        Ok([ran("1", "1"), api.Turn(draft.Code("2"), None)]),
      ),
    )
  let assert state.Terminal(running: True, ..) = after.screen
}

// A read that arrives after leaving a terminal or chat does not open it again.
pub fn stay_out_of_a_terminal_after_a_late_read_test() {
  let #(after, _) =
    cloud_client.update(
      files(),
      state.TurnsRead("terminal", Ok([ran("1", "1")])),
    )
  let assert state.Files(..) = after.screen
  let chat = api.Chat("chat", "box", "llm", True, [])
  let #(after, _) =
    cloud_client.update(files(), state.ChatRead("chat", Ok(chat)))
  let assert state.Files(..) = after.screen
}

// Escape leaves a terminal while its code is running.
pub fn leave_a_running_terminal_test() {
  let running =
    Model(..model(terminal([api.Turn(draft.Code("1"), None)], True)), back: [
      files().screen,
    ])
  let assert state.Files(..) = press(running, ["esc"]).screen
  let assert state.Terminal(..) = press(running, ["a"]).screen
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
