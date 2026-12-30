//// `/` opens the commands to switch between the structural shell and agent chat.
//// Commands are named after the CLI commands that do the same.

import etui/backend
import eyg/cli/internal/providers
import eyg/cli/overlay
import eyg/cli/tui/agent
import eyg/cli/tui/policies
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
    agent: Agent,
    provider_dir: String,
    shell: state.State,
    commands: Option(combobox.Combobox),
    menu: String,
    discovery: Int,
    quit: Bool,
  )
}

pub type Agent {
  PolicyError(String)
  Waiting(reason: String, start: fn(String, provider.Llm) -> agent.Agent)
  Active(agent.Agent)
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
  #("chat", "chat with the agent"),
  #("shell", "write and run EYG"),
  #("policy", "switch effect policy"),
  #("model", "list or type a model"),
  #("provider", "switch provider and clear chat"),
  #("check", "test provider connection"),
  #("clear", "forget this conversation"),
  #("quit", "leave the TUI"),
]

pub fn init(
  screen: Screen,
  agent: Agent,
  shell: state.State,
  provider_dir: String,
) -> App {
  let app =
    App(
      screen:,
      agent:,
      provider_dir:,
      shell:,
      commands: None,
      menu: "Commands",
      discovery: 0,
      quit: False,
    )
  case screen {
    Shell -> app
    Overlay -> show_chat(app)
  }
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
        Active(current) -> notice(App(..app, commands: None), current, message)
        _ -> #(app, [])
      }
    }
    Models(..), _, _ -> #(app, [])
    ShellTask(message), _, _ -> shell(app, state.Task(message))
    AgentTask(message), _, _ ->
      case app.agent {
        Active(chatting) -> {
          let #(chatting, effects) = agent.update(chatting, message)
          #(App(..app, agent: Active(chatting)), map(effects, AgentTask))
        }
        _ -> #(app, [])
      }
    Input(backend.KeyPress(_) as input, ..), Some(box), _
    | Input(backend.Paste(_) as input, ..), Some(box), _
    -> choose(app, box, input)
    Input(backend.KeyPress("/"), ..), None, Overlay ->
      case app.agent {
        Active(chatting) ->
          case agent.empty_draft(chatting) {
            True -> #(open(app), [])
            False -> chat(app, "/")
          }
        _ -> #(open(app), [])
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
        Active(chatting) -> #(
          App(..app, agent: Active(agent.paste(chatting, text))),
          [],
        )
        _ -> #(app, [])
      }
    Input(backend.MouseScroll(up: True, ..), limit), None, Overlay ->
      scroll(app, 3, limit)
    Input(backend.MouseScroll(up: False, ..), limit), None, Overlay ->
      scroll(app, -3, limit)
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
  case app.agent {
    Active(current) -> #(
      App(..app, agent: Active(agent.scroll_by(current, lines, limit(current)))),
      [],
    )
    _ -> #(app, [])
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
    Ok(#("chat", _)) -> #(show_chat(app), [])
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
      agent: Active(agent.Agent(..current, notice: Some(text))),
    ),
    [],
  )
}

fn picker(app: App, title, items) {
  App(..app, menu: title, commands: Some(combobox.new(items)))
}

fn select(app: App, menu, value) {
  case app.agent, menu, value {
    PolicyError(_), _, _ -> #(app, [])
    Active(current), "Commands", "clear" ->
      notice(app, agent.clear(current), "Conversation cleared")
    Active(current), _, _ if current.chat.status != chat.Ready ->
      notice(app, current, "Press Esc to stop or discard first")
    _, "Commands", "provider" -> #(pick_provider(app), [])
    _, "Provider (clears chat)", name if name != "" -> #(
      select_provider(app, name),
      [],
    )
    Active(current), "Commands", "policy" -> {
      let items =
        list.filter(policies.choices, fn(item) {
          current.trusted || item.0 != "custom"
        })
      #(picker(app, "Policy", items), [])
    }
    Active(current), "Policy", "custom" if !current.trusted ->
      notice(app, current, "No trusted project configuration")
    Active(current), "Policy", "read-only" -> apply_policy(app, current, value)
    Active(_), "Policy", "project-write" | Active(_), "Policy", "custom" -> #(
      picker(app, "Confirm " <> value, [
        #("cancel", "keep current access"),
        #("allow", "grant selected access"),
      ]),
      [],
    )
    Active(current), "Confirm " <> name, "allow" ->
      apply_policy(app, current, name)
    Active(current), "Commands", "model"
    | Active(current), "Commands", "check"
    -> {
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
              |> list.map(model_item)
            _ -> []
          }
          Models(ref, names)
        })
      #(picker(App(..app, discovery: ref), title, []), [task])
    }
    Active(current), "Model", name if name != "" -> {
      let llm = provider.Llm(..current.chat.llm, model: name)
      let updated = chat.Chat(..current.chat, llm:)
      notice(app, agent.Agent(..current, chat: updated), "Model changed")
    }
    _, _, _ -> #(app, [])
  }
}

fn chat(app: App, key) {
  case app.agent {
    Active(chatting) -> {
      let #(chatting, effects) = agent.key(chatting, key)
      #(App(..app, agent: Active(chatting)), map(effects, AgentTask))
    }
    _ -> #(app, [])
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

/// A policy can be prepared even when no provider has been configured yet.
pub fn prepare(session, state, preferences, trusted) {
  case session {
    Error(reason) -> PolicyError(reason)
    Ok(session) -> {
      use name, llm <- Waiting("Choose a provider with /provider.")
      let current = agent.new(session, state, preferences, name, llm)
      case trusted {
        True -> current
        False ->
          with_policy(
            agent.Agent(..current, trusted: False),
            "read-only",
            session.policy,
          )
      }
    }
  }
}

fn show_chat(app: App) {
  let app = App(..app, screen: Overlay)
  case app.agent {
    Waiting(..) -> pick_provider(app)
    _ -> app
  }
}

fn pick_provider(app: App) {
  case providers.list(app.provider_dir), app.agent {
    Error(reason), _ -> provider_error(app, reason)
    Ok([]), _ ->
      provider_error(
        app,
        "No providers. Create "
          <> app.provider_dir
          <> "/local.json, then use /provider.\n{\"provider\":\"ollama\",\"origin\":\"http://localhost:11434\",\"model\":\"llama3.2\"}",
      )
    Ok([name]), Waiting(..) -> select_provider(app, name)
    Ok(names), _ ->
      picker(
        app,
        "Provider (clears chat)",
        list.map(names, fn(name) { #(name, "") }),
      )
  }
}

fn provider_error(app: App, reason) {
  case app.agent {
    Waiting(..) as pending ->
      App(..app, screen: Overlay, agent: Waiting(..pending, reason:))
    Active(current) -> notice(app, current, reason).0
    PolicyError(_) -> app
  }
}

fn select_provider(app: App, name) {
  case providers.load(app.provider_dir, name), app.agent {
    Error(reason), _ -> provider_error(app, reason)
    Ok(llm), Waiting(start:, ..) ->
      App(..app, screen: Overlay, agent: Active(start(name, llm)))
    Ok(llm), Active(current) -> {
      let fresh = agent.clear(current)
      let updated =
        agent.Agent(..fresh, profile: name, chat: chat.Chat(..fresh.chat, llm:))
      notice(app, updated, "Provider changed. Use /model to discover models.").0
    }
    _, PolicyError(_) -> app
  }
}

fn model_item(model: provider.Model) {
  let hint = case model.capabilities {
    None -> ""
    Some(features) ->
      case list.contains(features, "tools") {
        True -> "tools"
        False -> "no tools advertised"
      }
  }
  #(model.id, hint)
}
