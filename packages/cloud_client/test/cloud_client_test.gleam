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
    session: api.Session("token", "member@example.test"),
    size: #(100, 30),
    screen:,
    back: [],
    status: state.Quiet,
    prompt: None,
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

// Listed boxes are shown on the boxes screen and not on another.
pub fn show_the_listed_boxes_test() {
  let home = api.Box("box", Some("home"), 1, "root")
  let listed = state.BoxesListed(Ok([home]))
  let #(after, _) = cloud_client.update(model(state.Boxes([], 0)), listed)
  assert state.Boxes([home], 0) == after.screen
  let #(after, _) = cloud_client.update(model(state.Secrets([], 0)), listed)
  assert state.Secrets([], 0) == after.screen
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
    terminal: api.Terminal(Some("terminal"), "box", 1),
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
    cloud_client.update(
      finished,
      state.TurnsRead("terminal", Ok(api.Transcript(2, read))),
    )
  let assert state.Terminal(running: False, turns: [turn], ..) = after.screen
  assert ran("1", "1") == turn
  let #(after, _) =
    cloud_client.update(
      finished,
      state.TurnsRead(
        "terminal",
        Ok(api.Transcript(4, [ran("1", "1"), api.Turn(draft.Code("2"), None)])),
      ),
    )
  let assert state.Terminal(running: True, ..) = after.screen
}

// A read that arrives after leaving a terminal or chat does not open it again.
pub fn stay_out_of_a_terminal_after_a_late_read_test() {
  let #(after, _) =
    cloud_client.update(
      files(),
      state.TurnsRead("terminal", Ok(api.Transcript(2, [ran("1", "1")]))),
    )
  let assert state.Files(..) = after.screen
  let chat = api.Chat(Some("chat"), "box", "llm", True, [])
  let #(after, _) =
    cloud_client.update(files(), state.ChatRead("chat", Ok(chat)))
  let assert state.Files(..) = after.screen
}

// Code is sent after the last event of the terminal, each event moves the cursor.
// Code sent from the terminal is shown once, an event already seen is ignored.
pub fn follow_the_events_of_a_terminal_test() {
  let running = model(terminal([api.Turn(draft.Code("1"), None)], True))
  let update = fn(model, sequence, update) {
    let #(model, _) =
      cloud_client.update(model, state.Updated("terminal", sequence, update))
    model
  }
  let sent = update(running, 2, api.Submitted(draft.Code("1")))
  let finished = update(sent, 3, api.Concluded(Ok("1")))
  let assert state.Terminal(
    terminal: api.Terminal(cursor: 3, ..),
    turns: [turn],
    running: False,
    ..,
  ) = finished.screen
  assert ran("1", "1") == turn
  assert finished == update(finished, 3, api.Progressed)
  // Code sent from elsewhere is shown as it runs.
  let assert state.Terminal(
    terminal: api.Terminal(cursor: 4, ..),
    turns: [_, api.Turn(draft.Code("2"), None)],
    running: True,
    ..,
  ) = update(finished, 4, api.Submitted(draft.Code("2"))).screen
  // A failed submission keeps the cursor.
  let #(after, _) =
    cloud_client.update(
      running,
      state.Submitted(
        "terminal",
        Error(api.Failed("Changed since it was read")),
      ),
    )
  let assert state.Terminal(
    terminal: api.Terminal(cursor: 1, ..),
    running: False,
    ..,
  ) = after.screen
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
      terminal: api.Terminal(Some("terminal"), "box", 1),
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

// A new terminal has no id until its first code is sent.
pub fn start_a_terminal_with_its_first_code_test() {
  let box = api.Box("box", Some("home"), 1, "root")
  let assert state.Terminal(terminal: api.Terminal(None, "box", ..), ..) as new =
    press(model(state.InBox(box, [], 0)), ["t"]).screen
  let started =
    model(
      state.Terminal(
        ..new,
        turns: [api.Turn(draft.Code("1"), None)],
        running: True,
      ),
    )
  let #(after, _) =
    cloud_client.update(
      started,
      state.TerminalStarted("box", Ok(#("terminal", 2))),
    )
  let assert state.Terminal(
    terminal: api.Terminal(Some("terminal"), "box", 2),
    turns: [api.Turn(draft.Code("1"), None)],
    running: True,
    ..,
  ) = after.screen
  let #(after, _) =
    cloud_client.update(
      started,
      state.TerminalStarted("box", Error(api.Failed("no box"))),
    )
  let assert state.Terminal(terminal: api.Terminal(None, ..), turns: [], ..) =
    after.screen
}

// A new chat has no id until its first message has a reply.
pub fn start_a_chat_with_its_first_message_test() {
  let box = api.Box("box", Some("home"), 1, "root")
  let #(after, _) =
    cloud_client.update(
      model(state.InBox(box, [], 0)),
      state.LlmsListed(box, Ok(["llm"])),
    )
  let assert state.Chat(
    chat: api.Chat(id: None, box: "box", llm: "llm", ..),
    ..,
  ) as new = after.screen
  let chat =
    api.Chat(Some("chat"), "box", "llm", False, [
      api.User("hi"),
      api.Assistant("hello", []),
    ])
  let #(after, _) =
    cloud_client.update(model(new), state.ChatStarted("box", Ok(chat)))
  let assert state.Chat(chat: shown, ..) = after.screen
  assert chat == shown
}
