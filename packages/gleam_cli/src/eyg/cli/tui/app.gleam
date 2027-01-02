//// `/` opens the commands to switch between the structural shell and agent chat.
//// Commands are named after the CLI commands that do the same.

import etui/backend
import eyg/cli/internal/providers
import eyg/cli/internal/roles
import eyg/cli/runtime
import eyg/cli/tui/agent
import eyg/cli/tui/code
import eyg/cli/tui/connect
import eyg/cli/tui/settings
import eyg/cli/tui/state
import eyg/hub/cache
import eyg/ir/tree as ir
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/execute
import loam/os
import loam/system
import morph/terminal/combobox
import overlay/chat
import overlay/llm/provider

pub type App {
  App(
    screen: Screen,
    runtime_context: runtime.Context,
    execute_state: execute.State,
    agent: Agent,
    dirs: os.Directories,
    shell: state.State,
    commands: Option(Dialog),
    pending_role: Option(#(String, ir.Reference)),
    make_default: Bool,
    discovery: Int,
    quit: Bool,
  )
}

pub type Dialog {
  Picker(title: String, box: combobox.Combobox)
  Connect(connect.Form)
}

pub type Agent {
  Waiting(reason: String, preferences: settings.Settings)
  Active(agent.Agent)
}

pub type Screen {
  Chat
  Shell
}

pub type Event {
  Input(backend.InputEvent, scroll_limit: fn(agent.Agent) -> Int)
  Models(Int, List(#(String, String)))
  RolesListed(Int, Result(List(String), String))
  RoleLoaded(Int, String, Result(Option(roles.Role), roles.LoadError))
  CacheUpdated(cache.ActionCompleted)
  ShellTask(state.Message)
  AgentTask(agent.Message)
}

pub const commands = [
  #("chat", "chat with the agent"),
  #("shell", "write and run EYG"),
  #("role", "switch role for shell and chat"),
  #("model", "list or type a model"),
  #("provider", "switch provider and clear chat"),
  #("connect", "save a provider and start a new chat"),
  #("check", "test provider connection"),
  #("clear", "forget this conversation"),
  #("quit", "leave the TUI"),
]

pub fn init(
  screen: Screen,
  runtime_context: runtime.Context,
  agent: Agent,
  scope: execute.Scope,
  execution: execute.State,
  dirs: os.Directories,
) -> App {
  let app =
    App(
      screen:,
      runtime_context:,
      execute_state: execution,
      agent:,
      dirs:,
      shell: state.init(scope, execution, runtime_context),
      commands: None,
      pending_role: None,
      make_default: False,
      discovery: 0,
      quit: False,
    )
  case screen {
    Shell -> app
    Chat -> show_chat(app)
  }
}

pub fn update(app: App, event: Event) -> #(App, List(system.Effect(Event))) {
  let #(next, effects) = transition(app, event)
  // Check a new tool call, or one waiting for the hub when a response arrives.
  let ready = case event, app.agent {
    CacheUpdated(_), _ -> True
    _, Active(agent.Agent(checking: Some(_), ..)) -> False
    _, _ -> True
  }
  let #(next, tasks) = case next.agent {
    Active(
      agent.Agent(performing: Some(ref), checking: Some(check), ..) as current,
    )
      if ready
    -> {
      let #(execution, checking, steps) =
        code.run(next.runtime_context, check, next.execute_state)
      let agent = Active(agent.Agent(..current, checking:))
      let tasks = map(steps, fn(step) { AgentTask(agent.Ran(ref, step)) })
      #(App(..next, agent:, execute_state: execution), tasks)
    }
    _ -> #(next, [])
  }
  let #(execute_state, loads) = execute.flush(next.execute_state, CacheUpdated)
  let effects =
    list.flatten([loads, tasks, effects])
    |> list.map(runtime.confine(_, next.runtime_context.workspace))
  #(App(..next, execute_state:), effects)
}

fn transition(app: App, event: Event) {
  case event, app.commands, app.screen {
    Input(backend.KeyPress("ctrl+q"), ..), _, _ -> #(App(..app, quit: True), [])
    RolesListed(ref, result), Some(Picker("Role", box)), _
      if ref == app.discovery
    ->
      case result {
        Error(reason) -> role_error(App(..app, commands: None), reason)
        Ok(names) -> {
          let items = list.map(names, fn(name) { #(name, "") })
          let box =
            combobox.Combobox(..box, items: list.append(box.items, items))
          #(App(..app, commands: Some(Picker("Role", box))), [])
        }
      }
    RolesListed(..), _, _ -> #(app, [])
    RoleLoaded(ref, name, result), Some(Picker("Loading role", _)), _
      if ref == app.discovery
    -> {
      case result {
        Error(roles.LoadError(_, Some(dependency))) ->
          resume_role(App(..app, pending_role: Some(#(name, dependency))))
        Error(roles.LoadError(reason, None)) ->
          role_error(App(..app, commands: None), reason)
        Ok(role) -> {
          let app = App(..app, commands: None)
          let runtime_context = runtime.Context(..app.runtime_context, role:)
          let agent = case app.agent {
            Active(current) -> Active(agent.Agent(..current, notice: None))
            waiting -> waiting
          }
          shell(App(..app, runtime_context:, agent:), state.ContextChanged)
        }
      }
    }
    RoleLoaded(..), _, _ -> #(app, [])
    Input(backend.KeyPress("esc"), ..), Some(Picker("Loading role", _)), _ -> #(
      App(..app, commands: None, pending_role: None),
      [],
    )
    Input(_, ..), Some(Picker("Loading role", _)), _ -> #(app, [])
    Input(backend.KeyPress(" "), ..), Some(Picker("Model", _)), _ -> #(
      App(..app, make_default: !app.make_default),
      [],
    )
    Models(ref, items), Some(Picker("Model", box)), _ if ref == app.discovery -> {
      let error = case items {
        [] -> Some("Discovery failed. Type a model ID.")
        _ -> None
      }
      let box = combobox.Combobox(..box, items:, error:)
      #(App(..app, commands: Some(Picker("Model", box))), [])
    }
    Models(ref, items), Some(Picker("Checking connection", _)), _
      if ref == app.discovery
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
    CacheUpdated(completed), _, _ -> {
      let cache = execute.apply(app.execute_state.cache, completed)
      let execute_state = execute.State(..app.execute_state, cache:)
      let #(app, effects) =
        shell(App(..app, execute_state:), state.CacheChanged)
      let #(app, more) = resume_role(app)
      #(app, list.append(effects, more))
    }
    ShellTask(message), _, _ -> shell(app, state.Task(message))
    AgentTask(message), _, _ ->
      case app.agent {
        Active(chatting) -> {
          let context = #(app.runtime_context, app.execute_state.origin)
          let #(chatting, effects) = agent.update(chatting, message, context)
          #(App(..app, agent: Active(chatting)), map(effects, AgentTask))
        }
        _ -> #(app, [])
      }
    Input(backend.KeyPress(_) as input, ..), Some(Connect(form)), _
    | Input(backend.Paste(_) as input, ..), Some(Connect(form)), _
    ->
      case connect.update(form, providers.directory(app.dirs), input) {
        connect.Updated(form) -> #(
          App(..app, commands: Some(Connect(form))),
          [],
        )
        connect.Cancelled -> #(App(..app, commands: None), [])
        connect.Saved(name) -> #(
          select_provider(App(..app, commands: None), name),
          [],
        )
      }
    Input(backend.KeyPress(_) as input, ..), Some(Picker(title, box)), _
    | Input(backend.Paste(_) as input, ..), Some(Picker(title, box)), _
    -> choose(app, title, box, input)
    Input(backend.KeyPress("/"), ..), None, Chat ->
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
    Input(backend.KeyPress("pageup"), limit), None, Chat ->
      scroll(app, 10, limit)
    Input(backend.KeyPress("pagedown"), limit), None, Chat ->
      scroll(app, -10, limit)
    Input(backend.KeyPress(key), ..), None, Chat -> chat(app, key)
    Input(backend.Paste(text), ..), None, Chat ->
      case app.agent {
        Active(chatting) -> #(
          App(..app, agent: Active(agent.paste(chatting, text))),
          [],
        )
        _ -> #(app, [])
      }
    Input(backend.MouseScroll(up: True, ..), limit), None, Chat ->
      scroll(app, 3, limit)
    Input(backend.MouseScroll(up: False, ..), limit), None, Chat ->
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
  App(..app, commands: Some(Picker("Commands", box)))
}

// The first command starting with what was typed.
fn command(typed) {
  case typed {
    "" -> Error(Nil)
    _ ->
      list.find(commands, fn(command) { string.starts_with(command.0, typed) })
  }
}

fn choose(app: App, title, box, input) {
  case combobox.update(input, box) {
    combobox.Updated(box) -> #(
      App(..app, commands: Some(Picker(title, box))),
      [],
    )
    combobox.Cancelled -> #(App(..app, commands: None), [])
    combobox.Selected(typed) if title == "Connect" -> {
      let dialog = case connect.new(providers.directory(app.dirs), typed) {
        Ok(form) -> Connect(form)
        Error(Nil) ->
          Picker(
            title,
            combobox.Combobox(..box, error: Some("Choose a provider")),
          )
      }
      #(App(..app, commands: Some(dialog)), [])
    }
    combobox.Selected(typed) -> {
      let app = App(..app, commands: None)
      case title {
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
      screen: Chat,
      agent: Active(agent.Agent(..current, notice: Some(text))),
    ),
    [],
  )
}

fn picker(app: App, title, items) {
  App(
    ..app,
    commands: Some(Picker(title, combobox.new(items))),
    make_default: False,
  )
}

// The shared fetch may finish before or after the role check reports it.
fn resume_role(app: App) {
  case app.pending_role {
    Some(#(name, dependency)) ->
      case cache.reference_in_progress(app.execute_state.cache, dependency) {
        True -> #(app, [])
        False -> select(App(..app, pending_role: None), "Role", name)
      }
    None -> #(app, [])
  }
}

fn role_error(app: App, reason) {
  case app.screen {
    Shell -> #(
      App(..app, shell: state.State(..app.shell, message: Some(reason))),
      [],
    )
    Chat -> #(provider_error(app, reason), [])
  }
}

fn select(app: App, menu, value) {
  case app.agent, menu, value {
    Active(current), "Commands", "clear" ->
      notice(app, agent.clear(current), "Conversation cleared")
    Active(current), "Commands", "role" if current.chat.status != chat.Ready ->
      role_error(app, "Stop or discard the chat turn first")
    Active(current), _, _ if current.chat.status != chat.Ready ->
      notice(app, current, "Press Esc to stop or discard first")
    _, "Commands", "connect" -> {
      let items =
        list.map(providers.presets, fn(preset) { #(preset.id, preset.label) })
      #(picker(app, "Connect", items), [])
    }
    _, "Commands", "provider" -> #(pick_provider(app), [])
    _, "Provider (clears chat)", name if name != "" -> #(
      select_provider(app, name),
      [],
    )
    _, "Commands", "role" -> {
      let ref = app.discovery + 1
      let task =
        roles.directory(app.dirs, app.runtime_context.workspace)
        |> roles.list
        |> system.map(RolesListed(ref, _))
      let access = case app.runtime_context.workspace {
        None -> "unrestricted access"
        Some(_) -> "everything in the workspace"
      }
      let items = [#("user", access)]
      #(picker(App(..app, discovery: ref), "Role", items), [task])
    }
    _, "Role", name if name != "" -> {
      let ref = app.discovery + 1
      let task =
        roles.directory(app.dirs, app.runtime_context.workspace)
        |> roles.try_load(name, app.execute_state)
        |> system.map(RoleLoaded(ref, name, _))
      #(picker(App(..app, discovery: ref), "Loading role", []), [task])
    }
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
        system.fetch_once(provider.models_request(llm.provider), True)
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
      let message = case app.make_default {
        False -> "Model changed"
        True -> {
          let directory = providers.directory(app.dirs)
          case
            providers.set_default_model(directory, current.provider_name, name)
          {
            Ok(Nil) -> "Model changed and saved as default"
            Error(reason) ->
              "Model changed, but could not save default: " <> reason
          }
        }
      }
      notice(app, agent.Agent(..current, chat: updated), message)
    }
    _, _, _ -> #(app, [])
  }
}

fn chat(app: App, key) {
  case app.agent {
    Active(chatting) -> {
      let context = #(app.runtime_context, app.execute_state.origin)
      let #(chatting, effects) = agent.key(chatting, key, context)
      #(App(..app, agent: Active(chatting)), map(effects, AgentTask))
    }
    _ -> #(app, [])
  }
}

fn shell(app: App, event) {
  let #(shell, execute_state, effects) =
    state.update(app.shell, event, app.runtime_context, app.execute_state)
  #(
    App(..app, shell:, execute_state:, quit: shell.quit),
    map(effects, ShellTask),
  )
}

fn map(effects, wrap) {
  list.map(effects, system.map(_, wrap))
}

pub fn prepare(preferences) {
  Waiting(
    "Choose a provider with /provider or add one with /connect.",
    preferences,
  )
}

fn show_chat(app: App) {
  let app = App(..app, screen: Chat)
  case app.agent {
    Waiting(..) -> pick_provider(app)
    _ -> app
  }
}

fn pick_provider(app: App) {
  let directory = providers.directory(app.dirs)
  case providers.list(directory), app.agent {
    Error(reason), _ -> provider_error(app, reason)
    Ok([]), _ -> provider_error(app, "No providers. Use /connect to add one.")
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
      App(..app, screen: Chat, agent: Waiting(..pending, reason:))
    Active(current) -> notice(app, current, reason).0
  }
}

fn select_provider(app: App, name) {
  case providers.load(providers.directory(app.dirs), name), app.agent {
    Error(reason), _ -> provider_error(app, reason)
    Ok(llm), Waiting(preferences:, ..) -> {
      let current = agent.new(preferences, name, llm)
      App(..app, screen: Chat, agent: Active(current))
    }
    Ok(llm), Active(current) -> {
      let fresh = agent.clear(current)
      let updated =
        agent.Agent(
          ..fresh,
          provider_name: name,
          chat: chat.Chat(..fresh.chat, llm:),
        )
      notice(app, updated, "Provider changed. Use /model to discover models.").0
    }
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
