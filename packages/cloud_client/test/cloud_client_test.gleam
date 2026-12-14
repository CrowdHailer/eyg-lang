import cloud_client
import cloud_client/api
import cloud_client/draft
import cloud_client/render
import cloud_client/state.{Model}
import etui/buffer
import etui/geometry
import etui/widgets/input
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import morph/terminal/textarea
import overlay/agent
import overlay/llm/chat as llm_chat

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
  api.Turn(code, Some(Ok(value)))
}

fn terminal(turns, running) {
  state.Terminal(
    terminal: api.Terminal(Some("terminal"), "box"),
    place: "home",
    turns:,
    draft: draft.code(),
    running:,
    scroll: 0,
    recalled: None,
  )
}

// A read of the journal that started before the result came back is dropped.
pub fn keep_a_result_over_an_earlier_read_test() {
  let finished = model(terminal([ran("1", "1")], False))
  let read = [api.Turn("1", None)]
  let #(after, _) =
    cloud_client.update(finished, state.TurnsRead("terminal", Ok(read)))
  let assert state.Terminal(running: False, turns: [turn], ..) = after.screen
  assert ran("1", "1") == turn
  let #(after, _) =
    cloud_client.update(
      finished,
      state.TurnsRead("terminal", Ok([ran("1", "1"), api.Turn("2", None)])),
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
  let read = api.Conversation(..api.unsent(), replying: True)
  let #(after, _) =
    cloud_client.update(files(), state.ChatRead("chat", Ok(read)))
  let assert state.Files(..) = after.screen
}

// A failed submission stops running, the terminal is read again.
pub fn a_failed_submission_stops_running_test() {
  let running = model(terminal([api.Turn("1", None)], True))
  let #(after, _) =
    cloud_client.update(
      running,
      state.Submitted(
        "terminal",
        Error(api.Failed("Changed since it was read")),
      ),
    )
  let assert state.Terminal(running: False, ..) = after.screen
}

// Escape leaves a terminal while its code is running.
pub fn leave_a_running_terminal_test() {
  let running =
    Model(..model(terminal([api.Turn("1", None)], True)), back: [
      files().screen,
    ])
  let assert state.Files(..) = press(running, ["esc"]).screen
  let assert state.Terminal(..) = press(running, ["a"]).screen
}

pub fn recall_earlier_code_test() {
  let terminal =
    state.Terminal(
      terminal: api.Terminal(Some("terminal"), "box"),
      place: "home",
      turns: [
        api.Turn("let x = 1", Some(Ok(""))),
        api.Turn("x", Some(Ok("1"))),
      ],
      draft: draft.code(),
      running: False,
      scroll: 0,
      recalled: None,
    )
  let assert state.Terminal(draft: recalled, recalled: Some(1), ..) =
    press(model(terminal), ["up"]).screen
  assert draft.recall("x") == recalled
  let assert state.Terminal(recalled: Some(2), ..) =
    press(model(terminal), ["up", "up", "up"]).screen
}

// A new terminal has no id until its first code is sent.
pub fn start_a_terminal_with_its_first_code_test() {
  let box = api.Box("box", Some("home"), 1, "root")
  let assert state.Terminal(terminal: api.Terminal(None, "box"), ..) as new =
    press(model(state.InBox(box, [], 0)), ["t"]).screen
  let started =
    model(state.Terminal(..new, turns: [api.Turn("1", None)], running: True))
  let #(after, _) =
    cloud_client.update(started, state.TerminalStarted("box", Ok("terminal")))
  let assert state.Terminal(
    terminal: api.Terminal(Some("terminal"), "box"),
    turns: [api.Turn("1", None)],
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

// A new chat has no id until it is started to send its first message.
pub fn start_a_chat_with_its_first_message_test() {
  let box = api.Box("box", Some("home"), 1, "root")
  let #(asked, _) =
    cloud_client.update(
      model(state.InBox(box, [], 0)),
      state.ProvidersListed(box, Ok(["local"])),
    )
  // The model of the provider is asked for, then the policy.
  let after =
    press(asked, ["q", "w", "e", "n", "enter", "o", "p", "e", "n", "enter"])
  let assert state.Chat(
    chat: api.Chat(
      id: None,
      box: "box",
      provider: "local",
      model: "qwen",
      policy: "open",
      ..,
    ),
    ..,
  ) as new = after.screen
  let sending = press(model(new), ["h", "i", "enter"])
  let assert state.Chat(
    chat: api.Chat(
      id: None,
      read: api.Conversation(
        replying: True,
        messages: [llm_chat.UserMessage("hi", [])],
        ..,
      ),
      ..,
    ),
    ..,
  ) = sending.screen
  // The chat takes no more messages until it has replied.
  let again = press(sending, ["h", "enter"])
  let assert state.Chat(draft: draft.Message(text), ..) = again.screen
  assert "h" == textarea.value(text)
  let #(after, _) =
    cloud_client.update(sending, state.ChatStarted("box", "hi", Ok("chat")))
  // The message is sent next, the chat is replying until it is read again.
  let assert state.Chat(
    chat: api.Chat(
      id: Some("chat"),
      read: api.Conversation(replying: True, ..),
      ..,
    ),
    ..,
  ) = after.screen
  let read =
    api.Conversation(..api.unsent(), failure: Some("The llm failed"), messages: [
      llm_chat.UserMessage("hi", []),
    ])
  let #(after, _) = cloud_client.update(after, state.ChatRead("chat", Ok(read)))
  let assert state.Chat(
    chat: api.Chat(read: api.Conversation(replying: False, ..), ..),
    ..,
  ) = after.screen
  assert string.contains(screen_text(after), "✘ The llm failed")
  // The failed reply is asked for again.
  let retried = press(after, ["ctrl+r"])
  let assert state.Chat(
    chat: api.Chat(
      read: api.Conversation(replying: True, failure: None, ..),
      ..,
    ),
    ..,
  ) = retried.screen
}

fn screen_text(model: state.Model) {
  let screen = render.render(model)
  let #(width, height) = model.size
  int.range(0, height, [], fn(rows, y) {
    let row =
      int.range(0, width, "", fn(acc, x) {
        acc
        <> buffer.cell_symbol(buffer.get_cell(screen, geometry.Position(x, y)))
      })
    [string.trim_end(row), ..rows]
  })
  |> list.reverse
  |> string.join("\n")
}

fn chat(replying, messages) {
  let read = api.Conversation(..api.unsent(), replying:, messages:)
  let chat = api.Chat(Some("chat"), "box", "", "", "", read)
  state.Chat(chat:, place: "home", draft: draft.message(), scroll: 0, ticks: 0)
}

// The code of each call is shown with what it returned.
pub fn show_the_code_and_results_of_calls_test() {
  let messages = [
    llm_chat.ToolResultMessage("call", "Output:\n3", []),
    llm_chat.AssistantMessage("", "", [agent.run_code("call", "!int_add(1, 2)")]),
    llm_chat.UserMessage("add", []),
  ]
  let text = screen_text(model(chat(False, messages)))
  assert string.contains(text, "│ !int_add(1, 2)")
  assert string.contains(text, "└ Output:")
}

// Calls are running until their results are recorded.
pub fn calls_run_while_replying_test() {
  let messages = [
    llm_chat.AssistantMessage("", "", [agent.run_code("call", "1")]),
    llm_chat.UserMessage("go", []),
  ]
  let text = screen_text(model(chat(True, messages)))
  assert string.contains(text, "running…")
}

// As in the CLI a message steers a chat that is replying, tab follows up and esc stops it.
pub fn steer_follow_up_and_stop_a_reply_test() {
  let replying = model(chat(True, [llm_chat.UserMessage("hi", [])]))
  let text = screen_text(replying)
  assert string.contains(text, "follow up")
  assert string.contains(text, "stop")
  let after = press(replying, ["a", "enter", "b", "tab"])
  let assert state.Chat(
    chat: api.Chat(
      read: api.Conversation(steering: ["a"], follow_ups: ["b"], ..),
      ..,
    ),
    draft: draft.Message(text),
    ..,
  ) = after.screen
  assert "" == textarea.value(text)
  let text = screen_text(after)
  assert string.contains(text, "a")
  assert string.contains(text, "b")
  let stopping = press(after, ["esc"])
  let assert state.Chat(..) = stopping.screen
  assert state.Working("Stopping") == stopping.status
}

// A failed reply is discarded with esc, why a reply stopped is shown until the next message.
pub fn discard_a_failed_reply_test() {
  let read =
    api.Conversation(..api.unsent(), failure: Some("The llm failed"), messages: [
      llm_chat.UserMessage("hi", []),
    ])
  let failed =
    model(state.Chat(
      chat: api.Chat(Some("chat"), "box", "", "", "", read),
      place: "home",
      draft: draft.message(),
      scroll: 0,
      ticks: 0,
    ))
  assert string.contains(screen_text(failed), "discard")
  assert state.Working("Stopping") == press(failed, ["esc"]).status
  let read = api.Conversation(..read, failure: None, notice: Some("stopped"))
  let #(stopped, _) =
    cloud_client.update(failed, state.ChatRead("chat", Ok(read)))
  assert string.contains(screen_text(stopped), "■ stopped")
  let sent = press(stopped, ["o", "k", "enter"])
  assert !string.contains(screen_text(sent), "■ stopped")
}
