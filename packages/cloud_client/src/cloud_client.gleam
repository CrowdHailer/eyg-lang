//// A terminal interface for EYG cloud that runs in the browser and only uses the service's API.
//// It is drawn as an etui buffer, see `cloud_client/screen`, and keys are handled as they are in a terminal.

import cloud_client/api
import cloud_client/draft
import cloud_client/render
import cloud_client/screen
import cloud_client/state.{
  type Message, type Model, type Screen, Model, Problem, Prompt, Quiet, Working,
}
import etui/widgets/input
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import lustre
import lustre/effect.{type Effect}
import morph/terminal/field

pub fn main() {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}

@external(javascript, "./cloud_client_ffi.mjs", "load")
fn load(key: String) -> String

@external(javascript, "./cloud_client_ffi.mjs", "store")
fn store(key: String, value: String) -> Nil

@external(javascript, "./cloud_client_ffi.mjs", "watch_size")
fn watch_size(resized: fn(Int, Int) -> Nil) -> Nil

@external(javascript, "./cloud_client_ffi.mjs", "watch_input")
fn watch_input(pasted: fn(String) -> Nil) -> Nil

@external(javascript, "./cloud_client_ffi.mjs", "after")
fn after(milliseconds: Int, then: fn() -> Nil) -> Nil

@external(javascript, "./cloud_client_ffi.mjs", "focus")
fn focus() -> Nil

fn init(_flags) -> #(Model, Effect(Message)) {
  let session = api.Session(token: load("token"), email: load("email"))
  let model =
    Model(
      session:,
      size: #(100, 30),
      screen: sign_in(),
      back: [],
      status: Quiet,
      prompt: None,
    )
  let watch = {
    use dispatch <- effect.from
    watch_size(fn(columns, rows) { dispatch(state.Resized(columns, rows)) })
    watch_input(fn(text) { dispatch(state.Pasted(text)) })
    focus()
  }
  case session.token {
    "" -> #(model, watch)
    _ -> {
      let #(model, effect) = home(model)
      #(model, effect.batch([watch, effect]))
    }
  }
}

fn sign_in() -> Screen {
  state.SignIn(input.state_new(), input.state_new(), 0, False)
}

fn view(model: Model) {
  screen.view(
    render.render(model),
    render.beside(model),
    state.Key,
    state.Scrolled,
    state.Clicked,
  )
}

pub fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    state.Resized(columns, rows) -> #(
      Model(..model, size: #(columns, rows)),
      effect.none(),
    )
    state.Key(key) ->
      case model.prompt {
        Some(prompt) -> prompted(model, prompt, key)
        None -> key_pressed(model, model.screen, key)
      }
    state.Pasted(text) -> pasted(model, text)
    state.Scrolled(lines) -> #(scroll(model, lines), effect.none())
    state.Clicked(..) -> #(model, effect.none())
    state.MakeBox(name) -> #(
      Model(..model, status: Working("Making " <> name)),
      api.create_box(model.session, name, state.BoxMade),
    )
    state.NameSecret(name) -> #(
      ask(
        model,
        "Value of " <> name,
        "the value, it is never shown again",
        True,
        fn(value) { state.SetSecret(name, value) },
      ),
      effect.none(),
    )
    state.SetSecret(name, value) -> #(
      Model(..model, status: Working("Setting " <> name)),
      api.set_secret(model.session, name, value, state.SecretChanged),
    )
    state.SignedIn(Error(api.SignedOut)) -> #(
      Model(..model, status: Problem("The email or password is not valid")),
      effect.none(),
    )
    // A token that is not valid signs the member out.
    state.SignedIn(Error(reason))
    | state.BoxesListed(Error(reason))
    | state.BoxMade(Error(reason))
    | state.Listed(_, Error(reason))
    | state.DirectoryRead(_, Error(reason))
    | state.FileRead(_, Error(reason))
    | state.TerminalOpened(_, _, Error(reason))
    | state.TurnsRead(_, Error(reason))
    | state.Halted(Error(reason))
    | state.LlmsListed(_, Error(reason))
    | state.ChatOpened(_, Error(reason))
    | state.ChatRead(_, Error(reason))
    | state.MessageSent(_, Error(reason))
    | state.SecretsListed(Error(reason))
    | state.SecretChanged(Error(reason)) -> failed(model, reason)
    state.SignedIn(Ok(session)) -> {
      keep(session)
      home(Model(..model, session:, status: Quiet))
    }
    state.SignedOut(_) -> {
      keep(api.signed_out)
      #(
        Model(..model, session: api.signed_out, screen: sign_in(), back: []),
        effect.none(),
      )
    }
    state.BoxesListed(Ok(boxes)) -> {
      case model.screen {
        state.Boxes(selected:, ..) -> #(
          Model(
            ..model,
            screen: state.Boxes(boxes, clamp(selected, boxes)),
            status: Quiet,
          ),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    }
    state.BoxMade(Ok(box)) -> open_box(model, box)
    state.Listed(listed, Ok(items)) ->
      case model.screen {
        state.InBox(box:, selected:, ..) if box.id == listed.id -> #(
          Model(
            ..model,
            screen: state.InBox(box, items, clamp(selected, items)),
            status: Quiet,
          ),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    state.DirectoryRead(path, Ok(#(root, entries))) ->
      case model.screen {
        state.Files(box:, path: from, ..) -> {
          let entries = sort(entries)
          #(
            Model(
              ..model,
              screen: state.Files(
                api.Box(..box, root:),
                path,
                entries,
                toward(entries, path, from),
                None,
              ),
              status: Quiet,
            ),
            effect.none(),
          )
        }
        _ -> #(model, effect.none())
      }
    state.FileRead(path, Ok(text)) ->
      case model.screen {
        state.Files(..) as files -> #(
          Model(
            ..model,
            screen: state.Files(..files, shown: Some(#(path, text))),
            status: Quiet,
          ),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    // The terminal has an id once its first code is sent, it is followed from where it was attached.
    state.TerminalStarted(box, reply) ->
      case model.screen {
        state.Terminal(terminal: api.Terminal(id: None, box: in, ..), ..) as open
          if in == box
        ->
          case reply {
            Ok(#(id, cursor)) -> #(
              Model(
                ..model,
                screen: state.Terminal(
                  ..open,
                  terminal: api.Terminal(Some(id), box, cursor),
                ),
              ),
              follow(model.session, id, cursor),
            )
            Error(reason) -> {
              let model =
                Model(
                  ..model,
                  screen: state.Terminal(..open, turns: [], running: False),
                )
              failed(model, reason)
            }
          }
        _ -> #(model, effect.none())
      }
    state.TerminalOpened(terminal, place, Ok(api.Transcript(cursor:, turns:))) -> {
      let terminal = api.Terminal(..terminal, cursor:)
      let screen =
        state.Terminal(
          terminal:,
          place:,
          turns:,
          draft: draft.program(),
          running: running(turns),
          scroll: 0,
          recalled: None,
        )
      let following = case terminal.id {
        Some(id) -> follow(model.session, id, cursor)
        None -> effect.none()
      }
      #(Model(..go(model, screen), status: Quiet), following)
    }
    // A terminal that is open is read again, such as after a submission failed.
    state.TurnsRead(id, Ok(api.Transcript(cursor:, turns:))) ->
      case model.screen {
        // A read that was overtaken by a later reply is dropped.
        state.Terminal(terminal:, turns: shown, ..) as screen
          if terminal.id == Some(id)
        -> {
          let terminal = api.Terminal(..terminal, cursor:)
          case progress(turns) >= progress(shown) {
            True -> #(
              Model(
                ..model,
                screen: state.Terminal(
                  ..screen,
                  terminal:,
                  turns:,
                  running: running(turns),
                ),
              ),
              follow(model.session, id, cursor),
            )
            False -> #(model, effect.none())
          }
        }
        _ -> #(model, effect.none())
      }
    // What the code returns arrives as an update.
    state.Submitted(id, reply) ->
      case model.screen {
        state.Terminal(terminal:, ..) as running if terminal.id == Some(id) ->
          case reply {
            Ok(_) -> #(model, effect.none())
            Error(reason) -> {
              let screen = state.Terminal(..running, running: False)
              let model = Model(..model, screen:)
              case reason {
                // The terminal is read again, it may have changed since it was read.
                api.Failed(reason) -> #(
                  Model(..model, status: Problem(reason)),
                  refresh(model.session, screen),
                )
                api.SignedOut -> failed(model, reason)
              }
            }
          }
        _ -> #(model, effect.none())
      }
    state.Updated(id, sequence, update) ->
      case model.screen {
        state.Terminal(terminal:, ..) as screen
          if terminal.id == Some(id) && sequence > terminal.cursor
        -> #(
          Model(..model, screen: updated(screen, sequence, update)),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    // The stream ended, such as when the service restarted, the terminal is followed again after a second.
    state.Unfollowed(id) -> {
      use dispatch <- with_effect(model)
      after(1000, fn() { dispatch(state.Follow(id)) })
    }
    state.Follow(id) ->
      case model.screen {
        state.Terminal(terminal:, ..) if terminal.id == Some(id) -> #(
          model,
          follow(model.session, id, terminal.cursor),
        )
        _ -> #(model, effect.none())
      }
    // The halted code ends with an update.
    state.Halted(Ok(Nil)) -> #(model, effect.none())
    state.LlmsListed(box, Ok([])) -> #(
      Model(
        ..model,
        status: Problem(
          "No llm is configured, chats are not available for " <> place(box),
        ),
      ),
      effect.none(),
    )
    // A chat is started by sending its first message.
    state.LlmsListed(box, Ok([llm, ..])) -> {
      let chat = api.Chat(None, box.id, llm, False, [])
      let screen =
        state.Chat(
          chat:,
          place: place(box),
          draft: draft.message(),
          arriving: #("", ""),
          scroll: 0,
        )
      #(go(model, screen), effect.none())
    }
    state.ChatStarted(box, reply) ->
      case model.screen {
        state.Chat(chat: api.Chat(id: None, box: in, ..) as chat, ..) as open
          if in == box
        ->
          case reply {
            Ok(chat) -> #(
              Model(..model, screen: state.Chat(..open, chat:), status: Quiet),
              poll(chat),
            )
            Error(reason) -> {
              let chat = api.Chat(..chat, replying: False, messages: [])
              failed(Model(..model, screen: state.Chat(..open, chat:)), reason)
            }
          }
        _ -> #(model, effect.none())
      }
    state.ChatOpened(place, Ok(chat)) -> {
      let screen =
        state.Chat(
          chat:,
          place:,
          draft: draft.message(),
          arriving: #("", ""),
          scroll: 0,
        )
      #(Model(..go(model, screen), status: Quiet), poll(chat))
    }
    state.ChatRead(id, Ok(chat)) ->
      case model.screen {
        state.Chat(chat: current, ..) as open if current.id == Some(id) -> {
          let model =
            Model(..model, screen: state.Chat(..open, chat:), status: Quiet)
          #(model, poll(chat))
        }
        _ -> #(model, effect.none())
      }
    state.MessageSent(id, Ok(Nil)) -> #(
      model,
      api.chat(model.session, id, state.ChatRead(id, _)),
    )
    state.Poll(id) ->
      case model.screen {
        state.Chat(chat:, ..) if chat.id == Some(id) -> #(
          model,
          effect.batch([
            api.chat(model.session, id, state.ChatRead(id, _)),
            api.arriving(model.session, id, state.Arrived(id, _)),
          ]),
        )
        _ -> #(model, effect.none())
      }
    state.Arrived(id, reply) ->
      case model.screen, reply {
        state.Chat(chat:, ..) as open, Ok(arriving) if chat.id == Some(id) -> #(
          Model(..model, screen: state.Chat(..open, arriving:)),
          effect.none(),
        )
        _, _ -> #(model, effect.none())
      }
    state.SecretsListed(Ok(names)) ->
      case model.screen {
        state.Secrets(selected:, ..) -> #(
          Model(
            ..model,
            screen: state.Secrets(names, clamp(selected, names)),
            status: Quiet,
          ),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    state.SecretChanged(Ok(Nil)) -> #(
      Model(..model, status: Quiet),
      api.secrets(model.session, state.SecretsListed),
    )
  }
}

fn failed(model: Model, reason: api.Failure) {
  case reason, model.screen {
    // A reply that was sent before signing out does not clear the form.
    api.SignedOut, state.SignIn(..) -> #(model, effect.none())
    api.SignedOut, _ -> {
      keep(api.signed_out)
      #(
        Model(
          ..model,
          session: api.signed_out,
          screen: sign_in(),
          back: [],
          status: Problem("Sign in to continue"),
        ),
        effect.none(),
      )
    }
    api.Failed(reason), _ -> #(
      Model(..model, status: Problem(reason)),
      effect.none(),
    )
  }
}

// The session is kept in the browser, it is signed in when the page is opened again.
fn keep(session: api.Session) {
  store("token", session.token)
  store("email", session.email)
}

// The events of a terminal after the cursor update it as they are recorded.
fn follow(session, id, cursor) -> Effect(Message) {
  let updated = fn(sequence, update) { state.Updated(id, sequence, update) }
  api.follow(session, id, cursor, updated, state.Unfollowed(id))
}

fn with_effect(model, run) {
  #(model, effect.from(run))
}

// Code sent from this terminal is shown when it is sent, its update is not shown again.
fn updated(screen: Screen, sequence, update) {
  let assert state.Terminal(terminal:, turns:, ..) = screen
  let terminal = api.Terminal(..terminal, cursor: sequence)
  case update, list.last(turns) {
    api.Submitted(input), Ok(api.Turn(sent, None)) if sent == input ->
      state.Terminal(..screen, terminal:, running: True)
    api.Submitted(input), _ ->
      state.Terminal(
        ..screen,
        terminal:,
        turns: list.append(turns, [api.Turn(input, None)]),
        running: True,
      )
    api.Concluded(outcome), _ -> {
      let turns =
        list.map(turns, fn(turn) {
          case turn.ended {
            None -> api.Turn(..turn, ended: Some(api.Ended([], outcome)))
            Some(_) -> turn
          }
        })
      state.Terminal(..screen, terminal:, turns:, running: False)
    }
    api.Progressed, _ -> state.Terminal(..screen, terminal:)
  }
}

// The boxes of the organisation, the first screen after signing in.
fn home(model: Model) {
  #(
    Model(
      ..model,
      screen: state.Boxes([], 0),
      back: [],
      status: Working("Loading boxes"),
    ),
    api.boxes(model.session, state.BoxesListed),
  )
}

// Show a screen, going back returns to the one shown now.
fn go(model: Model, screen: Screen) -> Model {
  Model(..model, screen:, back: [model.screen, ..model.back], status: Quiet)
}

// Return to the screen before, its contents are read again.
fn back(model: Model) {
  case model.back {
    [] -> #(model, effect.none())
    [screen, ..back] -> #(
      Model(..model, screen:, back:, status: Quiet),
      refresh(model.session, screen),
    )
  }
}

fn refresh(session, screen: Screen) -> Effect(Message) {
  case screen {
    state.Boxes(..) -> api.boxes(session, state.BoxesListed)
    state.InBox(box:, ..) -> api.listed(session, box, state.Listed(box, _))
    state.Secrets(..) -> api.secrets(session, state.SecretsListed)
    state.Terminal(terminal: api.Terminal(id: Some(id), ..), ..) ->
      api.transcript(session, id, state.TurnsRead(id, _))
    state.Files(box:, path:, ..) ->
      api.directory(session, box.id, path, state.DirectoryRead(path, _))
    _ -> effect.none()
  }
}

fn open_box(model: Model, box: api.Box) {
  let model = go(model, state.InBox(box, [], 0))
  #(
    Model(..model, status: Working("Loading " <> place(box))),
    api.listed(model.session, box, state.Listed(box, _)),
  )
}

fn open_terminal(model: Model, id: String, box: String, place: String) {
  #(
    Model(..model, status: Working("Opening the terminal")),
    api.transcript(model.session, id, state.TerminalOpened(
      api.Terminal(Some(id), box, 0),
      place,
      _,
    )),
  )
}

// A new terminal in the box, it starts when its first code is run.
fn new_terminal(model: Model, box: api.Box) {
  let screen =
    state.Terminal(
      terminal: api.Terminal(None, box.id, 0),
      place: place(box),
      turns: [],
      draft: draft.program(),
      running: False,
      scroll: 0,
      recalled: None,
    )
  #(go(model, screen), effect.none())
}

fn open_files(model: Model, box: api.Box) {
  let model = go(model, state.Files(box, "/", [], 0, None))
  #(
    Model(..model, status: Working("Reading the files")),
    api.directory(model.session, box.id, "/", state.DirectoryRead("/", _)),
  )
}

// While the chat is replying it is read again every half second.
fn poll(chat: api.Chat) -> Effect(Message) {
  case chat.id, chat.replying {
    Some(id), True -> {
      use dispatch <- effect.from
      after(500, fn() { dispatch(state.Poll(id)) })
    }
    _, _ -> effect.none()
  }
}

pub fn place(box: api.Box) -> String {
  case box.name {
    Some(name) -> name
    None -> "an unnamed box"
  }
}

fn ask(model: Model, label, placeholder, password, submit) {
  let widget = input.input_new(placeholder) |> input.with_password(password)
  Model(..model, prompt: Some(Prompt(label, widget, input.state_new(), submit)))
}

fn prompted(model: Model, prompt: state.Prompt, key) {
  case key {
    "esc" -> #(Model(..model, prompt: None), effect.none())
    "enter" -> {
      let value = string.trim(prompt.editing.value)
      update(Model(..model, prompt: None), prompt.submit(value))
    }
    _ -> {
      let editing = field.edit(prompt.widget, prompt.editing, key)
      #(Model(..model, prompt: Some(Prompt(..prompt, editing:))), effect.none())
    }
  }
}

fn key_pressed(model: Model, screen: Screen, key: String) {
  case screen {
    state.SignIn(..) -> signing_in(model, screen, key)
    state.Boxes(boxes:, selected:) ->
      case key {
        "up" | "k" | "down" | "j" -> #(
          Model(..model, screen: state.Boxes(boxes, move(key, selected, boxes))),
          effect.none(),
        )
        "enter" ->
          case list.drop(boxes, selected) {
            [box, ..] -> open_box(model, box)
            [] -> #(model, effect.none())
          }
        "n" -> #(
          ask(
            model,
            "New box",
            "a name, lowercase letters, digits and dashes",
            False,
            state.MakeBox,
          ),
          effect.none(),
        )
        "s" -> {
          let model = go(model, state.Secrets([], 0))
          #(model, refresh(model.session, model.screen))
        }
        "o" -> #(model, api.sign_out(model.session, state.SignedOut))
        _ -> #(model, effect.none())
      }
    state.InBox(box:, items:, selected:) ->
      case key {
        "up" | "k" | "down" | "j" -> #(
          Model(
            ..model,
            screen: state.InBox(box, items, move(key, selected, items)),
          ),
          effect.none(),
        )
        "enter" -> open_listed(model, box, items, selected)
        "t" -> new_terminal(model, box)
        "a" -> #(model, api.llms(model.session, state.LlmsListed(box, _)))
        "f" -> open_files(model, box)
        "esc" -> back(model)
        _ -> #(model, effect.none())
      }
    state.Files(..) -> browsing(model, screen, key)
    state.Terminal(..) -> in_terminal(model, screen, key)
    state.Chat(..) -> chatting(model, screen, key)
    state.Secrets(names:, selected:) ->
      case key {
        "up" | "k" | "down" | "j" -> #(
          Model(
            ..model,
            screen: state.Secrets(names, move(key, selected, names)),
          ),
          effect.none(),
        )
        "a" -> #(
          ask(
            model,
            "New secret",
            "NAME, uppercase letters, digits and underscores",
            False,
            state.NameSecret,
          ),
          effect.none(),
        )
        "d" ->
          case list.drop(names, selected) {
            [name, ..] -> #(
              Model(..model, status: Working("Deleting " <> name)),
              api.delete_secret(model.session, name, state.SecretChanged),
            )
            [] -> #(model, effect.none())
          }
        "esc" -> back(model)
        _ -> #(model, effect.none())
      }
  }
}

fn open_listed(model: Model, box: api.Box, items: List(api.Listed), selected) {
  case list.drop(items, selected) {
    [api.ListedTerminal(id:), ..] ->
      open_terminal(model, id, box.id, place(box))
    [api.ListedChat(id:), ..] -> #(
      Model(..model, status: Working("Opening the chat")),
      api.chat(model.session, id, state.ChatOpened(place(box), _)),
    )
    [] -> #(model, effect.none())
  }
}

// Tab moves through the fields and the line that switches between signing in and making an account.
fn signing_in(model: Model, screen: Screen, key) {
  let assert state.SignIn(email:, password:, field: at, signing_up:) = screen
  let fields = 2
  case key {
    "tab" | "down" -> #(
      Model(
        ..model,
        screen: state.SignIn(..screen, field: { at + 1 } % { fields + 1 }),
      ),
      effect.none(),
    )
    "shift+tab" | "up" -> #(
      Model(
        ..model,
        screen: state.SignIn(..screen, field: { at + fields } % { fields + 1 }),
      ),
      effect.none(),
    )
    "enter" if at == fields -> #(
      Model(
        ..model,
        screen: state.SignIn(..screen, signing_up: !signing_up, field: 0),
        status: Quiet,
      ),
      effect.none(),
    )
    "enter" -> #(
      Model(..model, status: Working("Signing in")),
      api.sign_in(email.value, password.value, signing_up, state.SignedIn),
    )
    _ -> {
      let edit = fn(editing) { field.edit(input.input_new(""), editing, key) }
      let screen = case at {
        0 -> state.SignIn(..screen, email: edit(email))
        1 -> state.SignIn(..screen, password: edit(password))
        _ -> screen
      }
      #(Model(..model, screen:), effect.none())
    }
  }
}

fn browsing(model: Model, screen: Screen, key) {
  let assert state.Files(box:, path:, entries:, selected:, shown:) = screen
  let selected_entry = list.drop(entries, selected) |> list.first
  case key {
    "up" | "k" | "down" | "j" -> #(
      Model(
        ..model,
        screen: state.Files(..screen, selected: move(key, selected, entries)),
      ),
      effect.none(),
    )
    "g" | "home" -> #(
      Model(..model, screen: state.Files(..screen, selected: 0)),
      effect.none(),
    )
    "G" | "end" -> #(
      Model(
        ..model,
        screen: state.Files(
          ..screen,
          selected: int.max(0, list.length(entries) - 1),
        ),
      ),
      effect.none(),
    )
    "enter" | "right" | "l" ->
      case selected_entry {
        Ok(api.Entry(name:, directory: True, ..)) -> {
          let path = join(path, name)
          #(
            Model(..model, status: Working("Reading " <> path)),
            api.directory(model.session, box.id, path, state.DirectoryRead(
              path,
              _,
            )),
          )
        }
        Ok(api.Entry(name:, directory: False, ..)) -> {
          let path = join(path, name)
          #(
            Model(..model, status: Working("Reading " <> path)),
            api.file(model.session, box.id, path, state.FileRead(path, _)),
          )
        }
        Error(Nil) -> #(model, effect.none())
      }
    "left" | "h" | "backspace" ->
      case path {
        "/" -> #(model, effect.none())
        _ -> {
          let parent = parent(path)
          #(
            Model(..model, status: Working("Reading " <> parent)),
            api.directory(model.session, box.id, parent, state.DirectoryRead(
              parent,
              _,
            )),
          )
        }
      }
    "~" | "/" -> #(
      model,
      api.directory(model.session, box.id, "/", state.DirectoryRead("/", _)),
    )
    "t" -> new_terminal(model, box)
    "esc" ->
      case shown {
        Some(_) -> #(
          Model(..model, screen: state.Files(..screen, shown: None)),
          effect.none(),
        )
        None -> back(model)
      }
    // A letter jumps to the next entry that starts with it.
    _ ->
      case string.length(key) {
        1 -> {
          let found =
            list.index_map(entries, fn(entry: api.Entry, i) { #(i, entry.name) })
            |> list.filter(fn(entry) {
              string.starts_with(
                string.lowercase(entry.1),
                string.lowercase(key),
              )
            })
          let next = case
            list.find(found, fn(entry) { entry.0 > selected }),
            found
          {
            Ok(#(i, _)), _ -> i
            Error(Nil), [#(i, _), ..] -> i
            Error(Nil), [] -> selected
          }
          #(
            Model(..model, screen: state.Files(..screen, selected: next)),
            effect.none(),
          )
        }
        _ -> #(model, effect.none())
      }
  }
}

fn running(turns: List(api.Turn)) {
  list.any(turns, fn(turn) { turn.ended == None })
}

// Turns are only added and finished, so a later read never has less progress.
fn progress(turns: List(api.Turn)) {
  let finished = list.count(turns, fn(turn) { turn.ended != None })
  finished * 1_000_000 + list.length(turns)
}

fn in_terminal(model: Model, screen: Screen, key) {
  let assert state.Terminal(
    terminal:,
    draft: current,
    running:,
    turns:,
    recalled:,
    ..,
  ) = screen
  let recalling = recalled != None || draft.is_empty(current)
  case key {
    "up" if recalling && !running -> recall(model, screen, turns, recalled, 1)
    "down" if recalled != None && !running ->
      recall(model, screen, turns, recalled, -1)
    // The first code of a terminal can only be halted once it has an id, when it has finished.
    "ctrl+x" if running ->
      case terminal.id {
        Some(id) -> #(
          Model(..model, status: Working("Halting")),
          api.halt(model.session, id, state.Halted),
        )
        None -> #(model, effect.none())
      }
    "pageup" -> #(scroll(model, 10), effect.none())
    "pagedown" -> #(scroll(model, -10), effect.none())
    // Running code carries on in the box after leaving the terminal.
    "esc" if running -> back(model)
    _ if running -> #(model, effect.none())
    _ ->
      case draft.key(current, key, []) {
        draft.Edited(current) -> #(
          Model(
            ..model,
            screen: state.Terminal(..screen, draft: current, recalled: None),
            status: Quiet,
          ),
          effect.none(),
        )
        draft.Send(draft.Ran(input), current) -> #(
          Model(
            ..model,
            screen: state.Terminal(
              ..screen,
              draft: current,
              turns: list.append(turns, [api.Turn(input, None)]),
              running: True,
              scroll: 0,
              recalled: None,
            ),
            status: Working("Running"),
          ),
          case terminal.id {
            Some(id) ->
              api.submit(
                model.session,
                id,
                terminal.cursor,
                input,
                state.Submitted(id, _),
              )
            None ->
              api.start_terminal(
                model.session,
                terminal.box,
                input,
                state.TerminalStarted(terminal.box, _),
              )
          },
        )
        draft.Send(draft.Said(_), _) -> #(model, effect.none())
        draft.Problem(reason) -> #(
          Model(..model, status: Problem(reason)),
          effect.none(),
        )
        draft.Unhandled ->
          case key {
            "esc" -> back(model)
            _ -> #(model, effect.none())
          }
      }
  }
}

fn recall(model: Model, screen: Screen, turns: List(api.Turn), recalled, by) {
  let count = list.length(turns)
  let at = option.unwrap(recalled, 0) + by
  case at < 1 || at > count {
    True -> #(model, effect.none())
    False -> {
      let assert [api.Turn(input:, ..), ..] = list.drop(turns, count - at)
      let assert state.Terminal(..) = screen
      #(
        Model(
          ..model,
          screen: state.Terminal(
            ..screen,
            draft: draft.recall(draft.program(), input),
            recalled: Some(at),
          ),
        ),
        effect.none(),
      )
    }
  }
}

fn chatting(model: Model, screen: Screen, key) {
  let assert state.Chat(chat:, draft: current, ..) = screen
  case key {
    "ctrl+x" if chat.replying ->
      case chat.id {
        Some(id) -> #(
          Model(..model, status: Working("Cancelling")),
          api.cancel_chat(model.session, id, state.MessageSent(id, _)),
        )
        None -> #(model, effect.none())
      }
    "pageup" -> #(scroll(model, 10), effect.none())
    "pagedown" -> #(scroll(model, -10), effect.none())
    _ ->
      case draft.key(current, key, []) {
        draft.Edited(current) -> #(
          Model(
            ..model,
            screen: state.Chat(..screen, draft: current),
            status: Quiet,
          ),
          effect.none(),
        )
        // Until the first message has a reply the chat has no id to send more to.
        draft.Send(draft.Said(_), _) if chat.id == None && chat.replying -> #(
          Model(..model, status: Working("Starting the chat")),
          effect.none(),
        )
        draft.Send(draft.Said(message), current) -> {
          let sent =
            api.Chat(
              ..chat,
              messages: list.append(chat.messages, [api.User(message)]),
              replying: True,
            )
          #(
            Model(
              ..model,
              screen: state.Chat(
                ..screen,
                chat: sent,
                draft: current,
                scroll: 0,
              ),
              status: Quiet,
            ),
            case chat.id {
              // A message sent while the chat is replying is added to that reply.
              Some(id) ->
                effect.batch([
                  api.send_message(
                    model.session,
                    id,
                    message,
                    state.MessageSent(id, _),
                  ),
                  poll(sent),
                ])
              None ->
                api.start_chat(
                  model.session,
                  chat.box,
                  chat.llm,
                  message,
                  state.ChatStarted(chat.box, _),
                )
            },
          )
        }
        draft.Send(draft.Ran(_), _) -> #(model, effect.none())
        draft.Problem(reason) -> #(
          Model(..model, status: Problem(reason)),
          effect.none(),
        )
        draft.Unhandled ->
          case key {
            "esc" -> back(model)
            _ -> #(model, effect.none())
          }
      }
  }
}

fn pasted(model: Model, text: String) {
  case model.prompt, model.screen {
    Some(prompt), _ -> {
      let editing =
        string.replace(text, "\n", " ")
        |> string.to_graphemes
        |> list.fold(prompt.editing, fn(editing, char) {
          input.insert_char(prompt.widget, editing, char)
        })
      #(Model(..model, prompt: Some(Prompt(..prompt, editing:))), effect.none())
    }
    None, state.Terminal(draft: current, ..) as screen ->
      case draft.paste(current, text) {
        draft.Edited(current) -> #(
          Model(..model, screen: state.Terminal(..screen, draft: current)),
          effect.none(),
        )
        draft.Problem(reason) -> #(
          Model(..model, status: Problem(reason)),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    None, state.Chat(draft: current, ..) as screen ->
      case draft.paste(current, text) {
        draft.Edited(current) -> #(
          Model(..model, screen: state.Chat(..screen, draft: current)),
          effect.none(),
        )
        _ -> #(model, effect.none())
      }
    _, _ -> #(model, effect.none())
  }
}

fn scroll(model: Model, lines) {
  case model.screen {
    state.Terminal(scroll:, ..) as screen ->
      Model(
        ..model,
        screen: state.Terminal(..screen, scroll: int.max(0, scroll + lines)),
      )
    state.Chat(scroll:, ..) as screen ->
      Model(
        ..model,
        screen: state.Chat(..screen, scroll: int.max(0, scroll + lines)),
      )
    _ -> model
  }
}

fn move(key, selected, items) {
  let last = int.max(0, list.length(items) - 1)
  case key {
    "up" | "k" -> int.max(0, selected - 1)
    _ -> int.min(last, selected + 1)
  }
}

fn clamp(selected, items) {
  int.max(0, int.min(selected, list.length(items) - 1))
}

// Directories first, then files, each in order of name.
fn sort(entries: List(api.Entry)) {
  list.sort(entries, fn(a, b) {
    case a.directory, b.directory {
      True, False -> order_lt()
      False, True -> order_gt()
      _, _ -> string.compare(a.name, b.name)
    }
  })
}

fn order_lt() {
  string.compare("a", "b")
}

fn order_gt() {
  string.compare("b", "a")
}

fn join(path, name) {
  case path {
    "/" -> "/" <> name
    _ -> path <> "/" <> name
  }
}

// Going up selects the directory that was left, the first entry otherwise.
fn toward(entries: List(api.Entry), path, from) {
  let base = segments(path)
  let left = segments(from)
  case list.split(left, list.length(base)) {
    #(prefix, [name, ..]) if prefix == base ->
      list.index_map(entries, fn(entry, i) { #(entry.name, i) })
      |> list.key_find(name)
      |> result.unwrap(0)
    _ -> 0
  }
}

fn segments(path) {
  string.split(path, "/") |> list.filter(fn(part) { part != "" })
}

fn parent(path) {
  case string.split(path, "/") |> list.filter(fn(part) { part != "" }) {
    [] | [_] -> "/"
    parts -> "/" <> string.join(list.take(parts, list.length(parts) - 1), "/")
  }
}
