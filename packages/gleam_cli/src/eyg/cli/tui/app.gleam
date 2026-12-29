//// `/` opens the commands to switch between the structural shell and agent chat.
//// Commands are named after the CLI commands that do the same.

import etui/backend
import eyg/cli/overlay
import eyg/cli/tui/agent
import eyg/cli/tui/policies
import eyg/cli/tui/profile
import eyg/cli/tui/settings
import eyg/cli/tui/state
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/system
import morph/terminal/combobox
import overlay/chat
import overlay/llm/provider

pub type App {
  App(
    screen: Screen,
    // Why there is no agent when it could not be configured.
    agent: Result(agent.Agent, String),
    shell: state.State,
    commands: Option(combobox.Combobox),
    menu: String,
    discovery: Int,
    secret: Option(#(String, String)),
    quit: Bool,
  )
}

pub type Screen {
  Overlay
  Shell
}

pub type Event {
  Input(backend.InputEvent, scroll_limit: fn(agent.Agent) -> Int)
  Models(Int, List(#(String, String)))
  ShellTask(state.Message)
  AgentTask(agent.Message)
}

pub const commands = [
  #("overlay", "chat with the agent"),
  #("chat", "chat with the agent, the same as /overlay"),
  #("shell", "write and run EYG"),
  #("policy", "switch effect policy"),
  #("model", "list or type a model"),
  #("provider", "switch provider and clear chat"),
  #("connect", "save a provider API key"),
  #("check", "test provider connection"),
  #("clear", "forget this conversation"),
  #("quit", "leave the TUI"),
]

pub fn init(
  screen: Screen,
  agent: Result(agent.Agent, String),
  shell: state.State,
) -> App {
  App(
    screen:,
    agent:,
    shell:,
    commands: None,
    menu: "Commands",
    discovery: 0,
    secret: None,
    quit: False,
  )
}

pub fn update(app: App, event: Event) -> #(App, List(system.Effect(Event))) {
  case event, app.commands, app.screen {
    Input(backend.KeyPress("ctrl+q"), ..), _, _ -> #(App(..app, quit: True), [])
    Models(ref, items), Some(box), _
      if ref == app.discovery && app.menu == "Model"
    -> {
      let error = case items {
        [] -> Some("Discovery failed. Type a model ID.")
        _ -> None
      }
      #(
        App(..app, commands: Some(combobox.Combobox(..box, items:, error:))),
        [],
      )
    }
    Models(ref, items), Some(_), _
      if ref == app.discovery && app.menu == "Checking connection"
    -> {
      let message = case items {
        [] -> "No models returned. Check credentials and endpoint."
        _ -> "Connected. Use /model to select a model."
      }
      case app.agent {
        Ok(current) -> notice(App(..app, commands: None), current, message)
        _ -> #(app, [])
      }
    }
    Models(..), _, _ -> #(app, [])
    ShellTask(message), _, _ -> shell(app, state.Task(message))
    AgentTask(message), _, _ ->
      case app.agent {
        Ok(chatting) -> {
          let #(chatting, effects) = agent.update(chatting, message)
          #(App(..app, agent: Ok(chatting)), map(effects, AgentTask))
        }
        Error(_) -> #(app, [])
      }
    Input(backend.KeyPress(_) as input, ..), _, _ if app.secret != None ->
      secret(app, input)
    Input(backend.Paste(_) as input, ..), _, _ if app.secret != None ->
      secret(app, input)
    Input(backend.KeyPress(_) as input, ..), Some(box), _
    | Input(backend.Paste(_) as input, ..), Some(box), _
    -> choose(app, box, input)
    Input(backend.KeyPress("/"), ..), None, Overlay ->
      case app.agent {
        Ok(chatting) ->
          case agent.empty_draft(chatting) {
            True -> #(open(app), [])
            False -> chat(app, "/")
          }
        Error(_) -> #(open(app), [])
      }
    Input(backend.KeyPress("/"), ..), None, Shell
      if app.shell.mode == state.Navigating
    -> #(open(app), [])
    Input(backend.KeyPress("pageup"), limit), None, Overlay ->
      scroll(app, 10, limit)
    Input(backend.KeyPress("pagedown"), limit), None, Overlay ->
      scroll(app, -10, limit)
    Input(backend.KeyPress(key), ..), None, Overlay -> chat(app, key)
    Input(backend.Paste(text), ..), None, Overlay ->
      case app.agent {
        Ok(chatting) -> #(
          App(..app, agent: Ok(agent.paste(chatting, text))),
          [],
        )
        Error(_) -> #(app, [])
      }
    Input(backend.MouseScroll(up: True, ..), limit), None, Overlay
      if app.secret == None
    -> scroll(app, 3, limit)
    Input(backend.MouseScroll(up: False, ..), limit), None, Overlay
      if app.secret == None
    -> scroll(app, -3, limit)
    Input(backend.MouseScroll(..), ..), _, _
    | Input(backend.MousePress(..), ..), _, _
    | Input(backend.MouseRelease(..), ..), _, _
    | Input(backend.MouseDrag(..), ..), _, _
    | Input(backend.MouseMove(..), ..), _, _
    -> #(app, [])
    // The shell always sees ticks and resizes, so it loads what it needs at the start.
    Input(input, ..), _, _ -> shell(app, state.Input(input))
  }
}

fn scroll(app: App, lines, limit) {
  let agent =
    result.map(app.agent, fn(current) {
      agent.scroll_by(current, lines, limit(current))
    })
  #(App(..app, agent:), [])
}

fn open(app: App) -> App {
  let box =
    combobox.Combobox(..combobox.new(commands), validate: fn(typed) {
      case command(typed) {
        Ok(_) -> Ok(Nil)
        Error(Nil) -> Error("Choose a command")
      }
    })
  App(..app, menu: "Commands", commands: Some(box))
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
      case app.menu {
        "Commands" -> execute(app, typed)
        menu -> select(app, menu, typed)
      }
    }
  }
}

fn execute(app: App, typed) {
  case command(typed) {
    Ok(#("overlay", _)) | Ok(#("chat", _)) -> #(App(..app, screen: Overlay), [])
    Ok(#("shell", _)) -> #(App(..app, screen: Shell), [])
    Ok(#("quit", _)) -> #(App(..app, quit: True), [])
    Ok(#(name, _)) -> select(app, "Commands", name)
    Error(Nil) -> #(app, [])
  }
}

fn notice(app: App, current: agent.Agent, text) {
  #(
    App(
      ..app,
      screen: Overlay,
      agent: Ok(agent.Agent(..current, notice: Some(text))),
    ),
    [],
  )
}

fn picker(app: App, title, items) {
  App(..app, menu: title, commands: Some(combobox.new(items)))
}

fn select(app: App, menu, value) {
  case app.agent {
    Error(_) -> #(app, [])
    Ok(current) ->
      case current.chat.status, menu, value {
        _, "Commands", "clear" -> {
          notice(app, agent.clear(current), "Conversation cleared")
        }
        chat.Running(..), _, _ | chat.Failed(..), _, _ ->
          notice(app, current, "Press Esc to stop or discard first")
        _, "Commands", "policy" -> #(
          picker(app, "Policy", available(current, policies.choices, "custom")),
          [],
        )
        _, "Policy", "custom"
        | _, "Provider (clears chat)", "project"
          if !current.trusted
        -> notice(app, current, "No trusted project configuration")
        _, "Policy", "read-only" -> apply_policy(app, current, value)
        _, "Policy", "project-write" | _, "Policy", "custom" -> #(
          picker(app, "Confirm " <> value, [
            #("cancel", "keep current access"),
            #("allow", "grant selected access"),
          ]),
          [],
        )
        _, "Confirm " <> name, "allow" -> apply_policy(app, current, name)
        _, "Commands", "connect" -> #(
          picker(app, "Connect", profile.connectable(current.settings)),
          [],
        )
        _, "Connect", name -> {
          case list.key_find(profile.connectable(current.settings), name) {
            Error(_) -> notice(app, current, "Choose a listed provider")
            Ok(_) -> #(App(..app, secret: Some(#(name, ""))), [])
          }
        }
        _, "Commands", "provider" -> #(provider_picker(app, current), [])
        _, "Commands", "model" | _, "Commands", "check" -> {
          let ref = app.discovery + 1
          let title = case value {
            "check" -> "Checking connection"
            _ -> "Model"
          }
          let llm = current.chat.llm
          let task =
            system.fetch(provider.models_request(llm.provider))
            |> system.map(fn(result) {
              let names = case result {
                Ok(response) if response.status == 200 ->
                  provider.models_response(llm.provider, response)
                  |> result.unwrap([])
                  |> list.map(profile.model_item)
                _ -> []
              }
              Models(ref, names)
            })
          #(picker(App(..app, discovery: ref), title, []), [task])
        }
        _, "Model", name if name != "" -> {
          let llm = provider.Llm(..current.chat.llm, model: name)
          let updated = chat.Chat(..current.chat, llm:)
          notice(app, agent.Agent(..current, chat: updated), "Model changed")
        }
        _, "Provider (clears chat)", name ->
          case profile.select(name, current.session.llm, current.settings) {
            Error(reason) -> notice(app, current, reason)
            Ok(llm) -> {
              let fresh = agent.clear(current)
              notice(
                app,
                agent.Agent(
                  ..fresh,
                  profile: name,
                  chat: chat.Chat(..fresh.chat, llm:),
                ),
                "Provider changed. Use /model to discover models.",
              )
            }
          }
        _, _, _ -> #(app, [])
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

fn apply_policy(app, current: agent.Agent, name) {
  case policies.prepare(name, current.original.policy) {
    Error(reason) -> notice(app, current, reason)
    Ok(policy) ->
      notice(app, with_policy(current, name, policy), "Policy changed")
  }
}

fn with_policy(current: agent.Agent, name, policy) {
  let description = case name {
    "read-only" ->
      "Read non-hidden project files only. No writes, network, env or exec."
    "project-write" ->
      "Read, write and append non-hidden project files only. No network, env, delete or exec."
    _ -> "Use the project's custom gates."
  }
  let base = current.original.provider_context
  let context =
    provider.Context(
      ..base,
      system_prompt: base.system_prompt <> "\nActive policy: " <> description,
    )
  let session =
    overlay.Session(..current.session, policy:, provider_context: context)
  let updated = chat.Chat(..current.chat, context:)
  agent.Agent(..current, session:, chat: updated, policy_name: name)
}

fn available(current: agent.Agent, items: List(#(String, String)), project) {
  list.filter(items, fn(item) { current.trusted || item.0 != project })
}

fn provider_picker(app, current: agent.Agent) {
  picker(
    app,
    "Provider (clears chat)",
    available(current, profile.choices_for(current.settings), "project"),
  )
}

/// Without a trusted project, overlay.setup has already prepared the read-only gates.
pub fn onboard(app: App) {
  case app.agent {
    Error(_) -> app
    Ok(current) -> {
      let current = with_policy(current, "read-only", current.session.policy)
      let current = agent.Agent(..current, trusted: False, profile: "local")
      case profile.preferred(current.settings, current.session.llm) {
        Ok(#(name, llm)) ->
          App(
            ..app,
            agent: Ok(
              agent.Agent(
                ..current,
                profile: name,
                chat: chat.Chat(..current.chat, llm:),
              ),
            ),
          )
        Error(_) if app.screen == Shell -> App(..app, agent: Ok(current))
        Error(_) -> provider_picker(App(..app, agent: Ok(current)), current)
      }
    }
  }
}

fn secret(app: App, input) {
  let assert Some(#(name, value)) = app.secret
  let assert Ok(current) = app.agent
  let closed = App(..app, secret: None)
  case input {
    backend.KeyPress("esc") -> #(closed, [])
    backend.KeyPress("enter") ->
      case settings.save(current.settings, name, value) {
        Error(reason) -> notice(closed, current, "Key not saved: " <> reason)
        Ok(_) -> select(closed, "Provider (clears chat)", name)
      }
    _ -> {
      let next = case input {
        backend.Paste(text) -> value <> text
        backend.KeyPress("backspace") -> string.drop_end(value, 1)
        backend.KeyPress(key) ->
          case string.length(key) == 1 {
            True -> value <> key
            False -> value
          }
        _ -> value
      }
      #(App(..app, secret: Some(#(name, next))), [])
    }
  }
}
