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

@external(javascript, "./cloud_client_ffi.mjs", "subscribe")
fn subscribe(path: String, token: String, changed: fn() -> Nil) -> fn() -> Nil

fn init(_flags) -> #(Model, Effect(Message)) {
  let token = load("token")
  let model =
    Model(
      token:,
      me: None,
      size: #(100, 30),
      screen: sign_in(),
      back: [],
      status: Quiet,
      prompt: None,
      unsubscribe: fn() { Nil },
    )
  let watch = {
    use dispatch <- effect.from
    watch_size(fn(columns, rows) { dispatch(state.Resized(columns, rows)) })
    watch_input(fn(text) { dispatch(state.Pasted(text)) })
    focus()
  }
  case token {
    "" -> #(model, watch)
    _ -> {
      let #(model, effect) = home(model)
      #(model, effect.batch([watch, effect]))
    }
  }
}

fn sign_in() -> Screen {
  state.SignIn(
    input.state_new(),
    input.state_new(),
    input.state_new(),
    0,
    False,
  )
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
      api.create_box(model.token, name, None, state.BoxMade),
    )
    state.CloneBox(id, name) -> #(
      Model(..model, status: Working("Cloning into " <> name)),
      api.create_box(model.token, name, Some(id), state.BoxMade),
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
      api.set_secret(model.token, name, value, state.SecretChanged),
    )
    // A token that is not valid signs the member out.
    state.SignedIn(Error(reason))
    | state.Met(Error(reason))
    | state.BoxesListed(Error(reason))
    | state.BoxMade(Error(reason))
    | state.BoxOpened(Error(reason))
    | state.Listed(_, Error(reason))
    | state.DirectoryRead(_, Error(reason))
    | state.FileRead(_, Error(reason))
    | state.TerminalStarted(_, Error(reason))
    | state.TerminalOpened(_, _, Error(reason))
    | state.Halted(Error(reason))
    | state.Cleared(Error(reason))
    | state.LlmsListed(_, Error(reason))
    | state.ChatStarted(_, Error(reason))
    | state.ChatOpened(_, Error(reason))
    | state.MessageSent(_, Error(reason))
    | state.SecretsListed(Error(reason))
    | state.SecretChanged(Error(reason)) -> failed(model, reason)
    state.SignedIn(Ok(token)) -> {
      store("token", token)
      home(Model(..model, token:, status: Quiet))
    }
    state.SignedOut(_) -> {
      store("token", "")
      #(
        Model(..model, token: "", me: None, screen: sign_in(), back: []),
        effect.none(),
      )
    }
    state.Met(Ok(me)) -> #(Model(..model, me: Some(me)), effect.none())
    state.BoxesListed(Ok(boxes)) ->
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
    state.BoxMade(Ok(box)) | state.BoxOpened(Ok(box)) -> open_box(model, box)
    state.Listed(box, Ok(items)) ->
      case box, model.screen {
        Some(_), state.InBox(box:, selected:, ..) -> #(
          Model(
            ..model,
            screen: state.InBox(box, items, clamp(selected, items)),
            status: Quiet,
          ),
          effect.none(),
        )
        None, state.Recent(selected:, ..) -> #(
          Model(
            ..model,
            screen: state.Recent(items, clamp(selected, items)),
            status: Quiet,
          ),
          effect.none(),
        )
        _, _ -> #(model, effect.none())
      }
    state.DirectoryRead(path, Ok(#(root, entries))) ->
      case model.screen {
        state.Files(box:, ..) -> #(
          Model(
            ..model,
            screen: state.Files(
              api.Box(..box, root:),
              path,
              sort(entries),
              0,
              None,
            ),
            status: Quiet,
          ),
          effect.none(),
        )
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
    state.TerminalStarted(place, Ok(terminal)) ->
      open_terminal(model, terminal, place)
    // A terminal that is open is read again as its journal changes.
    state.TerminalOpened(terminal, place, Ok(turns)) -> {
      let running = list.any(turns, fn(turn: api.Turn) { turn.ended == None })
      case model.screen {
        state.Terminal(terminal: open, ..) as screen if open.id == terminal.id -> #(
          Model(..model, screen: state.Terminal(..screen, turns:, running:)),
          effect.none(),
        )
        _ -> {
          let screen =
            state.Terminal(
              terminal:,
              place:,
              turns:,
              draft: draft.program(),
              running:,
              scroll: 0,
              recalled: None,
            )
          #(
            Model(..go(model, screen), status: Quiet),
            watch(model.token, terminal),
          )
        }
      }
    }
    state.Subscribed(unsubscribe) -> {
      model.unsubscribe()
      #(Model(..model, unsubscribe:), effect.none())
    }
    state.Streamed(id) ->
      case model.screen {
        state.Terminal(terminal:, place:, ..) if terminal.id == id -> #(
          model,
          api.turns(model.token, id, state.TerminalOpened(terminal, place, _)),
        )
        _ -> #(model, effect.none())
      }
    state.Submitted(id, reply) ->
      case model.screen {
        state.Terminal(terminal:, ..) as running if terminal.id == id -> {
          let #(turns, status) = case reply {
            Ok(turn) -> #(
              list.append(
                list.take(running.turns, list.length(running.turns) - 1),
                [turn],
              ),
              Quiet,
            )
            Error(api.Failed(reason)) -> #(running.turns, Problem(reason))
            Error(api.SignedOut) -> #(running.turns, Problem("Sign in again"))
          }
          #(
            Model(
              ..model,
              screen: state.Terminal(..running, turns:, running: False),
              status:,
            ),
            effect.none(),
          )
        }
        _ -> #(model, effect.none())
      }
    state.Halted(Ok(Nil)) -> #(
      Model(..model, status: Working("Halted")),
      refresh(model.token, model.screen),
    )
    state.Cleared(Ok(Nil)) -> #(
      Model(..model, status: Working("Cleared, earlier variables are gone")),
      effect.none(),
    )
    state.LlmsListed(box, Ok([])) -> #(
      Model(
        ..model,
        status: Problem(
          "No llm is configured, chats are not available for " <> place(box),
        ),
      ),
      effect.none(),
    )
    state.LlmsListed(box, Ok([llm, ..])) -> #(
      Model(..model, status: Working("Starting a chat")),
      api.start_chat(model.token, box.id, llm, state.ChatStarted(place(box), _)),
    )
    state.ChatStarted(place, Ok(id)) -> #(
      model,
      api.chat(model.token, id, state.ChatOpened(place, _)),
    )
    state.ChatOpened(place, Ok(chat)) ->
      case model.screen {
        state.Chat(chat: current, ..) as open if current.id == chat.id -> {
          let model =
            Model(..model, screen: state.Chat(..open, chat:), status: Quiet)
          #(model, poll(chat))
        }
        _ -> {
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
      }
    state.MessageSent(id, Ok(Nil)) -> #(
      model,
      api.chat(model.token, id, state.ChatOpened("", _)),
    )
    state.Poll(id) ->
      case model.screen {
        state.Chat(chat:, ..) if chat.id == id -> #(
          model,
          effect.batch([
            api.chat(model.token, id, state.ChatOpened("", _)),
            api.arriving(model.token, id, state.Arrived(id, _)),
          ]),
        )
        _ -> #(model, effect.none())
      }
    state.Arrived(id, reply) ->
      case model.screen, reply {
        state.Chat(chat:, ..) as open, Ok(arriving) if chat.id == id -> #(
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
      api.secrets(model.token, state.SecretsListed),
    )
  }
}

fn failed(model: Model, reason: api.Failure) {
  case reason {
    api.SignedOut -> {
      store("token", "")
      #(
        Model(
          ..model,
          token: "",
          me: None,
          screen: sign_in(),
          back: [],
          status: Problem("Sign in to continue"),
        ),
        effect.none(),
      )
    }
    api.Failed(reason) -> #(
      Model(..model, status: Problem(reason)),
      effect.none(),
    )
  }
}

// Follow the terminal's journal, it is read again when an entry is added.
fn watch(token, terminal: api.Terminal) -> Effect(Message) {
  use dispatch <- effect.from
  let unsubscribe =
    subscribe("/terminals/" <> terminal.id <> "/stream", token, fn() {
      dispatch(state.Streamed(terminal.id))
    })
  dispatch(state.Subscribed(unsubscribe))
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
    effect.batch([
      api.me(model.token, state.Met),
      api.boxes(model.token, state.BoxesListed),
    ]),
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
    [screen, ..back] -> {
      model.unsubscribe()
      #(
        Model(..model, screen:, back:, status: Quiet, unsubscribe: fn() { Nil }),
        refresh(model.token, screen),
      )
    }
  }
}

fn refresh(token, screen: Screen) -> Effect(Message) {
  case screen {
    state.Boxes(..) -> api.boxes(token, state.BoxesListed)
    state.Recent(..) -> api.listed(token, None, state.Listed(None, _))
    state.InBox(box:, ..) ->
      api.listed(token, Some(box), state.Listed(Some(box), _))
    state.Secrets(..) -> api.secrets(token, state.SecretsListed)
    state.Terminal(terminal:, place:, ..) ->
      api.turns(token, terminal.id, state.TerminalOpened(terminal, place, _))
    state.Files(box:, path:, ..) ->
      api.directory(token, box.id, path, state.DirectoryRead(path, _))
    _ -> effect.none()
  }
}

fn open_box(model: Model, box: api.Box) {
  let model = go(model, state.InBox(box, [], 0))
  #(
    Model(..model, status: Working("Loading " <> place(box))),
    api.listed(model.token, Some(box), state.Listed(Some(box), _)),
  )
}

fn open_terminal(model: Model, terminal: api.Terminal, place: String) {
  #(
    Model(..model, status: Working("Opening the terminal")),
    api.turns(model.token, terminal.id, state.TerminalOpened(terminal, place, _)),
  )
}

fn open_files(model: Model, box: api.Box) {
  let model = go(model, state.Files(box, "/", [], 0, None))
  #(
    Model(..model, status: Working("Reading the files")),
    api.directory(model.token, box.id, "/", state.DirectoryRead("/", _)),
  )
}

// While the chat is replying it is read again every half second.
fn poll(chat: api.Chat) -> Effect(Message) {
  case chat.replying {
    False -> effect.none()
    True -> {
      use dispatch <- effect.from
      after(500, fn() { dispatch(state.Poll(chat.id)) })
    }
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
        "c" ->
          case list.drop(boxes, selected) {
            [box, ..] -> #(
              ask(
                model,
                "Clone " <> place(box),
                "the name of the copy",
                False,
                state.CloneBox(box.id, _),
              ),
              effect.none(),
            )
            [] -> #(model, effect.none())
          }
        "t" -> #(
          Model(..model, status: Working("Starting a terminal")),
          api.start_terminal(model.token, None, state.TerminalStarted(
            "a new unnamed box",
            _,
          )),
        )
        "r" -> {
          let model = go(model, state.Recent([], 0))
          #(model, refresh(model.token, model.screen))
        }
        "s" -> {
          let model = go(model, state.Secrets([], 0))
          #(model, refresh(model.token, model.screen))
        }
        "o" -> #(model, api.sign_out(model.token, state.SignedOut))
        _ -> #(model, effect.none())
      }
    state.Recent(items:, selected:) ->
      case key {
        "up" | "k" | "down" | "j" -> #(
          Model(
            ..model,
            screen: state.Recent(items, move(key, selected, items)),
          ),
          effect.none(),
        )
        "enter" -> open_listed(model, items, selected, "")
        "esc" -> back(model)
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
        "enter" -> open_listed(model, items, selected, place(box))
        "t" -> #(
          Model(..model, status: Working("Starting a terminal")),
          api.start_terminal(model.token, Some(box.id), state.TerminalStarted(
            place(box),
            _,
          )),
        )
        "a" -> #(model, api.llms(model.token, state.LlmsListed(box, _)))
        "f" -> open_files(model, box)
        "c" -> #(
          ask(
            model,
            "Clone " <> place(box),
            "the name of the copy",
            False,
            state.CloneBox(box.id, _),
          ),
          effect.none(),
        )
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
              api.delete_secret(model.token, name, state.SecretChanged),
            )
            [] -> #(model, effect.none())
          }
        "esc" -> back(model)
        _ -> #(model, effect.none())
      }
  }
}

fn open_listed(model: Model, items: List(api.Listed), selected, place) {
  case list.drop(items, selected) {
    [api.Listed(kind: api.TerminalBy(_), id:, box:, box_name:, ..), ..] ->
      open_terminal(model, api.Terminal(id, box), named(box_name, place))
    [api.Listed(kind: api.ChatWith(_), id:, box_name:, ..), ..] -> #(
      Model(..model, status: Working("Opening the chat")),
      api.chat(model.token, id, state.ChatOpened(named(box_name, place), _)),
    )
    [] -> #(model, effect.none())
  }
}

fn named(box_name, place) {
  case box_name, place {
    Some(name), _ -> name
    None, "" -> "an unnamed box"
    None, place -> place
  }
}

// Tab moves through the fields and the line that switches between signing in and making an account.
fn signing_in(model: Model, screen: Screen, key) {
  let assert state.SignIn(
    email:,
    password:,
    organisation:,
    field: at,
    signing_up:,
  ) = screen
  let fields = case signing_up {
    True -> 3
    False -> 2
  }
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
    "enter" -> {
      let organisation = case signing_up {
        True -> Some(organisation.value)
        False -> None
      }
      #(
        Model(..model, status: Working("Signing in")),
        api.sign_in(email.value, password.value, organisation, state.SignedIn),
      )
    }
    _ -> {
      let edit = fn(editing) { field.edit(input.input_new(""), editing, key) }
      let screen = case at {
        0 -> state.SignIn(..screen, email: edit(email))
        1 -> state.SignIn(..screen, password: edit(password))
        2 if signing_up ->
          state.SignIn(..screen, organisation: edit(organisation))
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
            api.directory(model.token, box.id, path, state.DirectoryRead(
              path,
              _,
            )),
          )
        }
        Ok(api.Entry(name:, directory: False, ..)) -> {
          let path = join(path, name)
          #(
            Model(..model, status: Working("Reading " <> path)),
            api.file(model.token, box.id, path, state.FileRead(path, _)),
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
            api.directory(model.token, box.id, parent, state.DirectoryRead(
              parent,
              _,
            )),
          )
        }
      }
    "~" | "/" -> #(
      model,
      api.directory(model.token, box.id, "/", state.DirectoryRead("/", _)),
    )
    "t" -> #(
      Model(..model, status: Working("Starting a terminal")),
      api.start_terminal(model.token, Some(box.id), state.TerminalStarted(
        place(box),
        _,
      )),
    )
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
    "ctrl+x" if running -> #(
      Model(..model, status: Working("Halting")),
      api.halt(model.token, terminal.id, state.Halted),
    )
    "ctrl+l" -> #(model, api.clear(model.token, terminal.id, state.Cleared))
    "pageup" -> #(scroll(model, 10), effect.none())
    "pagedown" -> #(scroll(model, -10), effect.none())
    // Up with nothing written selects code run before, as in the EYG shell.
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
          api.submit(model.token, terminal.id, input, state.Submitted(
            terminal.id,
            _,
          )),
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
    "ctrl+x" if chat.replying -> #(
      Model(..model, status: Working("Cancelling")),
      api.cancel_chat(model.token, chat.id, state.MessageSent(chat.id, _)),
    )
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
            effect.batch([
              // A message sent while the chat is replying is added to that reply.
              api.send_message(
                model.token,
                chat.id,
                message,
                !chat.replying,
                state.MessageSent(chat.id, _),
              ),
              poll(sent),
            ]),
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

fn parent(path) {
  case string.split(path, "/") |> list.filter(fn(part) { part != "" }) {
    [] | [_] -> "/"
    parts -> "/" <> string.join(list.take(parts, list.length(parts) - 1), "/")
  }
}
