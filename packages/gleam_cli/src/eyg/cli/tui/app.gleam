//// The TUI starts with the agent, `/` opens the commands to switch to the shell and back.
//// Commands are named after the CLI commands that do the same.

import etui/backend
import eyg/cli/tui/agent
import eyg/cli/tui/state
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import loam/system
import morph/terminal/combobox

pub type App {
  App(
    screen: Screen,
    // Why there is no agent when it could not be configured.
    agent: Result(agent.Agent, String),
    shell: state.State,
    commands: Option(combobox.Combobox),
    quit: Bool,
  )
}

pub type Screen {
  Overlay
  Shell
}

pub type Event {
  Input(backend.InputEvent)
  ShellTask(state.Message)
  AgentTask(agent.Message)
}

pub const commands = [
  #("overlay", "chat with the agent"),
  #("chat", "chat with the agent, the same as /overlay"),
  #("shell", "write and run EYG"),
  #("quit", "leave the TUI"),
]

pub fn init(agent: Result(agent.Agent, String), shell: state.State) -> App {
  App(screen: Overlay, agent:, shell:, commands: None, quit: False)
}

pub fn update(app: App, event: Event) -> #(App, List(system.Effect(Event))) {
  case event, app.commands, app.screen {
    Input(backend.KeyPress("ctrl+q")), _, _ -> #(App(..app, quit: True), [])
    ShellTask(message), _, _ -> shell(app, state.Task(message))
    AgentTask(message), _, _ ->
      case app.agent {
        Ok(chatting) -> {
          let #(chatting, effects) = agent.update(chatting, message)
          #(App(..app, agent: Ok(chatting)), map(effects, AgentTask))
        }
        Error(_) -> #(app, [])
      }
    Input(backend.KeyPress(_) as input), Some(box), _
    | Input(backend.Paste(_) as input), Some(box), _
    -> choose(app, box, input)
    Input(backend.KeyPress("/")), None, Overlay ->
      case app.agent {
        Ok(chatting) ->
          case agent.empty_draft(chatting) {
            True -> #(open(app), [])
            False -> chat(app, "/")
          }
        Error(_) -> #(open(app), [])
      }
    Input(backend.KeyPress("/")), None, Shell
      if app.shell.mode == state.Navigating
    -> #(open(app), [])
    Input(backend.KeyPress(key)), None, Overlay -> chat(app, key)
    Input(backend.Paste(text)), None, Overlay ->
      case app.agent {
        Ok(chatting) -> #(
          App(..app, agent: Ok(agent.paste(chatting, text))),
          [],
        )
        Error(_) -> #(app, [])
      }
    // The shell always sees ticks and resizes, so it loads what it needs at the start.
    Input(input), _, _ -> shell(app, state.Input(input))
  }
}

fn open(app: App) -> App {
  let box =
    combobox.Combobox(..combobox.new(commands), validate: fn(typed) {
      case command(typed) {
        Ok(_) -> Ok(Nil)
        Error(Nil) -> Error("Choose a command")
      }
    })
  App(..app, commands: Some(box))
}

// The first command starting with what was typed.
fn command(typed) {
  case typed {
    "" -> Error(Nil)
    _ ->
      list.find(commands, fn(command) { string.starts_with(command.0, typed) })
  }
}

fn choose(app: App, box, input) {
  case combobox.update(input, box) {
    combobox.Updated(box) -> #(App(..app, commands: Some(box)), [])
    combobox.Cancelled -> #(App(..app, commands: None), [])
    combobox.Selected(typed) -> {
      let app = App(..app, commands: None)
      case command(typed) {
        Ok(#("overlay", _)) | Ok(#("chat", _)) -> #(
          App(..app, screen: Overlay),
          [],
        )
        Ok(#("shell", _)) -> #(App(..app, screen: Shell), [])
        Ok(_quit) -> #(App(..app, quit: True), [])
        Error(Nil) -> #(app, [])
      }
    }
  }
}

fn chat(app: App, key) {
  case app.agent {
    Ok(chatting) -> {
      let #(chatting, effects) = agent.key(chatting, key)
      #(App(..app, agent: Ok(chatting)), map(effects, AgentTask))
    }
    Error(_) -> #(app, [])
  }
}

fn shell(app: App, event) {
  let #(shell, effects) = state.update(app.shell, event)
  #(App(..app, shell:, quit: shell.quit), map(effects, ShellTask))
}

fn map(effects, wrap) {
  list.map(effects, system.map(_, wrap))
}
