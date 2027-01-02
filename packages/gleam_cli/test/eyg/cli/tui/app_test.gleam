import etui/backend
import etui/geometry
import eyg/cli/helpers
import eyg/cli/internal/providers
import eyg/cli/internal/roles
import eyg/cli/runtime
import eyg/cli/tui/agent
import eyg/cli/tui/app
import eyg/cli/tui/code
import eyg/cli/tui/helpers as h
import eyg/cli/tui/settings
import eyg/cli/tui/state
import eyg/cli/tui/view
import eyg/cli/tui/view/agent as agent_view
import eyg/hub/cache
import eyg/interpreter/evaluation
import eyg/interpreter/simple_debug
import eyg/interpreter/value
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/bit_array
import gleam/dict
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/platform/computer
import loam/sandbox
import loam/system
import loam/workspace
import morph/buffer
import morph/repl/history
import morph/terminal/textarea
import multiformats/cid/v1
import overlay/agent as overlay_agent
import overlay/chat
import overlay/llm/chat as llm_chat
import overlay/llm/provider
import overlay/llm/provider/mistral
import plinthx/node/fs
import plinthx/node/path
import simplifile
import touch_grass/policy
import touch_grass/role
import touch_grass/source

fn context() {
  let input =
    "{
  standard_out: (text) -> { Pass(!string_append(\"checked: \", text)) },
  standard_in: Pass,
  exit: Pass,
  write_file: (_) -> { Mock(Error(\"writes disabled\")) }
}"
  let effects = computer.effects()
  let rules =
    policy.match_rules(effects, [
      #("StandardOut", policy.PolicyField("standard_out")),
      #("StandardIn", policy.PolicyField("standard_in")),
      #("Exit", policy.PolicyField("exit")),
      #("WriteFile", policy.PolicyField("write_file")),
    ])
  let assert evaluation.Done(Ok(gates)) =
    policy.prepare(input, source.Inline, rules)
  let context =
    runtime.Context("/", Some(role.Role("limited", role.Cyan, gates)), None)
  #(context, helpers.state())
}

fn new() {
  with_limits([])
}

fn with_limits(limits) {
  let #(context, eyg_state) = context()
  let config =
    settings.Settings(..settings.defaults(), limits: dict.from_list(limits))
  let llm =
    provider.Llm(provider.Mistral(mistral.Config("misty_secret")), "le-chonk")
  let agent = agent.new(config, "work", llm)
  app.init(
    app.Chat,
    context,
    app.Active(agent),
    [],
    eyg_state,
    helpers.config.dirs,
  )
}

fn input(app: app.App, event) {
  let area = geometry.rect_new(0, 0, 80, 12)
  let unrestricted = runtime.unrestricted(app.runtime_context)
  let limit = agent_view.scroll_limit(area, agent_view.cache(), unrestricted, _)
  app.update(app, app.Input(event, limit))
}

fn keys(app, keys) {
  list.fold(keys, #(app, []), fn(acc, key) {
    let #(app, effects) = input(acc.0, backend.KeyPress(key))
    #(app, list.append(acc.1, effects))
  })
}

fn chatting(app: app.App) {
  let assert app.Active(chatting) = app.agent
  chatting
}

fn screen_text(app, width, height) {
  let area = geometry.rect_new(0, 0, width, height)
  view.render_app(app, area, agent_view.cache()) |> h.buffer_text
}

pub fn chat_starts_with_the_agent_test() {
  let app = new()
  assert app.screen == app.Chat
  assert string.contains(screen_text(app, 80, 20), "EYG agent")
}

pub fn slash_switches_to_the_shell_and_back_test() {
  let #(app, _) = keys(new(), ["/"])
  let assert Some(_) = app.commands
  assert string.contains(screen_text(app, 80, 20), "Commands")
  let #(app, _) = keys(app, ["s", "h", "enter"])
  assert app.screen == app.Shell
  assert app.commands == None
  assert string.contains(screen_text(app, 80, 20), "EYG shell")

  let #(app, _) = keys(app, ["/", "c", "h", "a", "t", "enter"])
  assert app.screen == app.Chat
  assert app.commands == None
}

pub fn escape_closes_the_commands_test() {
  let #(app, _) = keys(new(), ["/", "esc"])
  assert app.commands == None
  assert app.screen == app.Chat
}

pub fn slash_in_a_message_is_text_test() {
  let #(app, _) = keys(new(), ["a", "/"])
  assert app.commands == None
  assert textarea.value(chatting(app).draft) == "a/"
}

pub fn long_draft_follows_the_cursor_test() {
  let draft = "one\ntwo\nthree\nfour\nfive\nsix\nseven"
  let #(app, _) = input(new(), backend.Paste(draft))
  let #(app, _) = keys(app, ["!"])
  assert string.contains(screen_text(app, 60, 10), "seven!")
  let #(app, _) = keys(app, ["ctrl+home"])
  assert string.contains(screen_text(app, 60, 10), "> one")
}

pub fn wheel_and_page_keys_scroll_the_same_conversation_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let text = string.repeat("middle\n", 24) <> "end of reply"
  let reply = llm_chat.Completion("", text, [])
  let #(app, _) = app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  let #(app, _) = keys(app, ["n", "e", "x", "t"])
  let bottom = screen_text(app, 80, 12)
  assert string.contains(bottom, "end of reply")

  let #(app, _) = input(app, backend.MouseScroll(1, 1, True))
  let scrolled = screen_text(app, 80, 12)
  assert !string.contains(scrolled, "end of reply")
  assert string.contains(scrolled, "> next")
  let #(app, _) = keys(app, ["pagedown"])
  assert screen_text(app, 80, 12) == bottom

  // Batched input can reverse direction before the next frame is drawn.
  let #(app, _) = keys(app, list.repeat("pageup", 4))
  let #(back, _) = input(app, backend.MouseScroll(1, 1, False))
  assert string.contains(screen_text(app, 80, 12), "> hi")
  assert !string.contains(screen_text(back, 80, 12), "> hi")
}

pub fn slash_while_entering_text_in_the_shell_is_text_test() {
  let #(app, _) = keys(new(), ["/", "s", "h", "enter", "s", "/"])
  assert app.commands == None
  let assert state.FreeInput(input:, ..) = app.shell.mode
  assert input.value == "/"
}

pub fn quit_command_test() {
  let #(app, _) = keys(new(), ["/", "q", "enter"])
  assert app.quit
}

fn start_chat(dirs) {
  start(app.Chat, dirs)
}

fn start(screen, dirs) {
  app.init(
    screen,
    runtime.Context("/project", None, None),
    app.prepare(settings.defaults()),
    [],
    h.execute_state(),
    dirs,
  )
}

pub fn unconfigured_agent_test() {
  use dirs <- helpers.with_config_dir
  let app = start_chat(dirs)
  assert string.contains(screen_text(app, 80, 20), "No providers")
  assert string.contains(screen_text(app, 80, 20), "/connect")
  let #(app, effects) = keys(app, ["h", "enter"])
  assert effects == []
  let #(app, _) = keys(app, ["/", "s", "h", "enter"])
  assert app.screen == app.Shell
}

pub fn model_default_is_opt_in_and_survives_reloading_the_provider_test() {
  use dirs <- helpers.with_config_dir
  let directory = providers.directory(dirs)
  let file = path.join(directory, "work.json")
  let profile =
    "{
      \"provider\": \"mistral\",
      \"api_key\": \"a\\\"secret\",
      \"model\": \"old\",
      \"extra\": {\"model\": \"keep me\", \"options\": [true, null, 0.5, 3, [], {}]}
    }"
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let assert Ok(_) = fs.write_exclusive(file, profile, 0o600)
  let app = start_chat(dirs)

  let #(app, _) = keys(app, ["/", "m", "enter", " ", "esc"])
  assert chatting(app).chat.llm.model == "old"
  let #(app, _) = keys(app, ["/", "m", "enter"])
  assert string.contains(screen_text(app, 80, 20), "[ ] Make default (Space")
  let #(app, _) = keys(app, ["a", " ", "b", " ", "enter"])
  assert chatting(app).chat.llm.model == "ab"
  assert fs.read_utf8(file) == Ok(profile)

  let #(app, _) = keys(app, ["/", "m", "enter", " "])
  let models = [#("first", ""), #("second", "")]
  let #(app, _) = app.update(app, app.Models(app.discovery, models))
  let #(app, _) = keys(app, ["down", "down"])
  assert string.contains(screen_text(app, 80, 20), "[x] Make default")
  assert fs.read_utf8(file) == Ok(profile)
  let #(app, _) = keys(app, ["enter"])
  assert chatting(app).chat.llm.model == "second"
  assert providers.load(directory, "work") == Ok(chatting(app).chat.llm)
  let assert Ok(saved) = fs.read_utf8(file)
  assert string.contains(saved, "\n  \"model\": \"second\"")
  assert string.contains(
    saved,
    "\"extra\": { \"model\": \"keep me\", \"options\": [ true, null, 0.5, 3, [], {} ] }",
  )
}

pub fn failed_default_save_keeps_the_context_model_and_reports_the_error_test() {
  use dirs <- helpers.with_config_dir
  let app = app.App(..new(), dirs:)
  let #(app, _) = keys(app, ["/", "m", "enter", "x", " ", "enter"])
  assert chatting(app).chat.llm.model == "x"
  let assert Some(message) = chatting(app).notice
  assert string.contains(message, "could not save default")
}

pub fn connect_sets_up_private_profiles_from_an_empty_chat_test() {
  let choices = [
    #("mistral", "api.mistral.ai", "/v1/models"),
    #("ollama", "ollama.com", "/api/tags"),
    #("openai", "api.openai.com", "/v1/models"),
  ]
  use choice <- list.each(choices)
  use dirs <- helpers.with_config_dir
  let #(name, host, endpoint) = choice
  let assert #(app, []) =
    keys(start_chat(dirs), ["/", "c", "o", "n", "n", "e", "c", "t", "enter"])
  assert string.contains(screen_text(app, 80, 20), name)
  let assert #(app, []) =
    keys(app, list.append(string.to_graphemes(name), ["enter"]))
  assert string.contains(screen_text(app, 80, 20), "Name:  " <> name)
  let assert #(app, []) = input(app, backend.Paste("secret/token+123\n"))
  let screen = screen_text(app, 80, 20)
  assert !string.contains(screen, "secret")
  assert string.contains(screen, "Token: ***")
  let assert #(app, []) = keys(app, ["enter", "enter"])
  assert app.commands == None
  assert chatting(app).provider_name == name
  assert textarea.value(chatting(app).draft) == ""
  let file = path.join(providers.directory(dirs), name <> ".json")
  let assert Ok(stat) = fs.lstat(file)
  assert fs.mode(stat) % 0o1000 == 0o600
  let llm = chatting(start_chat(dirs)).chat.llm
  assert llm == chatting(app).chat.llm
  let req = provider.models_request(llm.provider)
  assert req.host == host
  assert req.path == endpoint
  assert request.get_header(req, "authorization")
    == Ok("Bearer secret/token+123")
}

pub fn connect_warns_as_the_name_changes_and_can_replace_a_profile_test() {
  use dirs <- helpers.with_config_dir
  let directory = providers.directory(dirs)
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let file = path.join(directory, "mistral.json")
  let assert Ok(_) = simplifile.write(file, "original")
  let assert #(app, []) =
    keys(start_chat(dirs), ["/", "c", "o", "enter", "down", "enter"])
  assert string.contains(screen_text(app, 80, 20), "already exists")
  let assert #(app, []) = keys(app, ["k", "e", "y", "tab", "2"])
  assert !string.contains(screen_text(app, 80, 20), "already exists")
  let assert #(app, []) = keys(app, ["enter"])
  assert chatting(app).provider_name == "mistral2"
  assert simplifile.read(file) == Ok("original")

  let assert #(app, []) = keys(app, ["/", "c", "o", "enter", "o", "p", "enter"])
  let assert #(app, []) = input(app, backend.Paste("replacement"))
  let assert #(app, []) = keys(app, ["enter", "ctrl+u"])
  let assert #(app, []) = input(app, backend.Paste("mistral"))
  let screen = screen_text(app, 80, 20)
  assert string.contains(screen, "already exists")
  assert !string.contains(screen, "replacement")
  let assert #(cancelled, []) = keys(app, ["esc"])
  assert cancelled.commands == None
  assert chatting(cancelled).provider_name == "mistral2"
  assert simplifile.read(file) == Ok("original")

  let assert #(app, []) = keys(app, ["enter"])
  assert chatting(app).provider_name == "mistral"
  let assert Ok(provider.Llm(provider.OpenAI(_) as saved, _)) =
    providers.load(directory, "mistral")
  assert chatting(app).chat.llm.provider == saved
}

pub fn connect_rejects_missing_tokens_and_unsafe_file_names_test() {
  use dirs <- helpers.with_config_dir
  let assert #(app, []) =
    keys(start_chat(dirs), ["/", "c", "o", "enter", "m", "enter", "enter"])
  assert string.contains(screen_text(app, 80, 20), "Enter a token")
  let assert #(app, []) = keys(app, ["k", "enter", "ctrl+u"])
  list.each(["", "../escape", ".hidden", "nested/file", "a\\b"], fn(name) {
    let assert #(app, []) = input(app, backend.Paste(name))
    let assert #(app, []) = keys(app, ["enter"])
    assert string.contains(screen_text(app, 80, 20), "Enter a provider name")
  })
  assert providers.list(providers.directory(dirs)) == Ok([])
}

pub fn connect_rejects_an_oversized_paste_instead_of_saving_a_partial_token_test() {
  use dirs <- helpers.with_config_dir
  let assert #(app, []) =
    keys(start_chat(dirs), ["/", "c", "o", "enter", "m", "enter"])
  let assert #(app, []) = input(app, backend.Paste(string.repeat("x", 4097)))
  assert string.contains(screen_text(app, 80, 20), "Paste is too long")
  let assert #(app, []) = keys(app, ["enter", "enter"])
  assert string.contains(screen_text(app, 80, 20), "Enter a token")
  assert providers.list(providers.directory(dirs)) == Ok([])
}

fn choose_role(app, name, sandbox) {
  let assert #(app, [list]) = keys(app, ["/", "r", "enter"])
  let assert #(sandbox.Returned(listed), _) = sandbox.run(list, sandbox)
  let assert #(app, []) = app.update(app, listed)
  let assert #(app, [load]) =
    keys(app, list.append(string.to_graphemes(name), ["enter"]))
  let assert #(sandbox.Returned(loaded), _) = sandbox.run(load, sandbox)
  let assert #(app, []) = app.update(app, loaded)
  app
}

fn write_as_agent(app: app.App, sandbox) {
  "perform WriteFile({path: \"out\", contents: !string_to_binary(\"data\")})"
  |> run_as_agent(app, _, sandbox)
}

fn run_as_agent(app: app.App, code, sandbox) {
  let assert #(sandbox.Returned(code.Returned(result:)), _) =
    h.run(app.runtime_context, code, app.execute_state)
    |> runtime.confine(app.runtime_context.workspace)
    |> sandbox.run(sandbox)
  result
}

pub fn role_applies_to_existing_shell_bindings_without_a_provider_test() {
  use dirs, sandbox <- helpers.with_roles
  let app = start(app.Shell, dirs)
  let define =
    "let write = (path) -> { perform WriteFile({path, contents: !string_to_binary(\"data\")}) } {}"
  let assert #(app, []) = input(app, backend.Paste(define))
  let assert #(app, []) = keys(app, ["enter"])
  let assert [_, ..] = app.shell.history
  let call = "write(\"out\")"
  let assert #(app, []) = input(app, backend.Paste(call))
  let draft = buffer.source(app.shell.buffer)
  let history = app.shell.history
  let app = choose_role(app, "reader", sandbox)
  assert app.screen == app.Shell
  assert string.contains(screen_text(app, 80, 20), "reader ·")
  assert app.shell.history == history
  assert buffer.source(app.shell.buffer) == draft
  let app = choose_role(app, "broken", sandbox)
  assert app.screen == app.Shell
  let assert Some(error) = app.shell.message
  assert string.contains(error, "broken.eyg")
  let assert #(app, []) = keys(app, ["enter"])
  let assert [history.Entry(outcome:, effects: [], ..), ..] = app.shell.history
  assert outcome
    == history.Success(
      Some(value.error(value.String("write_file denied by policy"))),
    )

  let app = choose_role(app, "user", sandbox)
  let assert #(app, []) = input(app, backend.Paste(call))
  let assert #(_, [system.WriteFileBits(path, _, _)]) = keys(app, ["enter"])
  assert path == "/project/out"
}

pub fn a_workspace_does_not_limit_the_provider_test() {
  let sandbox = sandbox.sandbox() |> sandbox.with_directory("/project")
  let assert #(sandbox.Returned(Ok(workspace)), _) =
    sandbox.run(workspace.open("/project"), sandbox)
  let context = runtime.Context("/", None, Some(workspace))
  let app = app.App(..new(), runtime_context: context)
  assert !string.contains(screen_text(app, 80, 20), "full access")
  let host = runtime.Context("/", None, None)
  let on_host = app.App(..app, runtime_context: host)
  assert string.contains(screen_text(on_host, 80, 20), "full access")
  let assert #(_, [system.FetchOnce(local: True, ..)]) =
    keys(app, ["/", "m", "enter"])
}

pub fn roles_and_effects_are_from_the_workspace_test() {
  use dirs, sandbox <- helpers.with_roles
  let sandbox =
    sandbox
    |> sandbox.with_file("/project/secret", "")
    |> sandbox.with_file(
      "/project/nested/.eyg/roles/looker.eyg",
      "let read_directory = (path) -> { Pass(path) }
       {colour: Green({}), policy: (_) -> { {read_directory, ..import \"/policy.eyg\".deny_all} }}",
    )
  let assert Ok(policy) =
    simplifile.read("../../eyg_packages/overlay/policy.eyg")
  let sandbox = sandbox.with_file(sandbox, "/project/nested/policy.eyg", policy)
  let assert #(sandbox.Returned(Ok(workspace)), sandbox) =
    sandbox.run(workspace.open("/project/nested"), sandbox)
  let app = start(app.Shell, dirs)
  let app =
    app.App(..app, runtime_context: runtime.Context("/", None, Some(workspace)))
  assert string.contains(screen_text(app, 80, 20), "user in nested ·")
  let run = fn(app: app.App, code) {
    let assert #(app, []) = input(app, backend.Paste(code))
    let assert #(app, [effect]) = keys(app, ["enter"])
    let assert #(sandbox.Returned(message), _) = sandbox.run(effect, sandbox)
    let assert #(app, []) = app.update(app, message)
    let assert [history.Entry(outcome: history.Success(Some(value)), ..), ..] =
      app.shell.history
    simple_debug.inspect(value)
  }
  let list = "perform ReadDirectory(\"/\")"
  let listing = run(app, list)
  assert string.contains(listing, "policy.eyg")
  assert !string.contains(listing, "secret")
  let app = choose_role(app, "looker", sandbox)
  assert string.contains(screen_text(app, 80, 20), "looker in nested ·")
  assert run(app, list) == listing
  assert write_as_agent(app, sandbox)
    == Ok("Error(\"write_file denied by policy\")")
  let assert Error(reason) =
    run_as_agent(
      app,
      "perform Exec({program: \"git\", arguments: [], directory: \"/\", environment: []})",
      sandbox,
    )
  assert string.contains(reason, "Exec")
}

pub fn shell_rechecks_the_draft_and_gates_effects_after_resuming_test() {
  use dirs, sandbox <- helpers.with_roles
  let app = app.App(..new(), dirs:)
  let assert #(app, []) = keys(app, ["/", "s", "h", "enter"])
  let code = "let _ = perform Sleep(5) perform StandardIn({})"
  let assert #(app, []) = input(app, backend.Paste(code))
  let assert [_, ..] = buffer.block_errors(app.shell.buffer)
  let assert #(app, []) = keys(app, ["enter"])
  assert app.shell.history == []
  let app = choose_role(app, "reader", sandbox)
  assert buffer.block_errors(app.shell.buffer) == []
  let assert #(app, [system.Wait(5, _) as wait]) = keys(app, ["enter"])
  let assert #(sandbox.Returned(done), _) = sandbox.run(wait, sandbox)
  let assert #(app, []) = app.update(app, done)
  assert app.shell.mode == state.Navigating
  let assert [history.Entry(outcome:, ..)] = app.shell.history
  assert outcome
    == history.Success(
      Some(value.error(value.String("standard_in denied by policy"))),
    )
  let assert #(app, []) = keys(app, ["/", "c", "h", "enter"])
  assert write_as_agent(app, sandbox)
    == Ok("Error(\"write_file denied by policy\")")
  let assert #(_, [system.FetchStream(request, _), _]) =
    keys(app, ["?", "enter"])
  let assert Ok(body) = bit_array.to_string(request.body)
  assert string.contains(body, "Active role: reader")
}

pub fn shell_records_only_the_output_passed_by_the_role_test() {
  let #(app, _) = keys(new(), ["/", "s", "h", "enter"])
  let assert #(app, []) =
    input(app, backend.Paste("perform StandardOut(\"hi\")"))
  let assert #(app, []) = keys(app, ["enter"])
  let assert [history.Entry(effects:, ..)] = app.shell.history
  assert effects
    == [#("StandardOut", #(value.String("checked: hi"), value.unit()))]
}

pub fn shell_waits_for_an_import_in_a_gate_and_ignores_cancelled_results_test() {
  use dirs, sandbox <- helpers.with_roles
  let directory = roles.directory(dirs, None)
  let sandbox =
    sandbox
    |> sandbox.with_file(
      path.join(directory, "prefix.eyg"),
      "let p = import \"./shared/policy.eyg\"
       let standard_out = (text) -> {
         Pass(!string_append(import \"./shared/prefix.eyg\", text))
       }
       {colour: Blue({}), policy: (_) -> { {standard_out, ..p.deny_all} }}",
    )
    |> sandbox.with_file(path.join(directory, "shared/prefix.eyg"), "\"ok: \"")
  let app = choose_role(start(app.Shell, dirs), "prefix", sandbox)
  let assert #(sandbox.Returned(code.Wrote("ok: hi", _)), _) =
    h.run(app.runtime_context, "perform StandardOut(\"hi\")", app.execute_state)
    |> sandbox.run(sandbox)
  let assert #(app, []) =
    input(app, backend.Paste("perform StandardOut(\"hi\")"))
  let assert #(app, [read]) = keys(app, ["enter"])
  let assert #(sandbox.Returned(message), _) = sandbox.run(read, sandbox)
  let assert #(cancelled, []) = keys(app, ["esc"])
  let assert #(cancelled, []) = app.update(cancelled, message)
  let assert [history.Entry(outcome: history.Aborted("Cancelled"), ..)] =
    cancelled.shell.history
  let assert #(app, []) = app.update(app, message)
  let assert [history.Entry(effects:, ..)] = app.shell.history
  assert effects == [#("StandardOut", #(value.String("ok: hi"), value.unit()))]
}

pub fn chat_starts_as_user_and_changes_roles_without_changing_the_conversation_test() {
  use dirs, sandbox <- helpers.with_roles
  let sandbox = sandbox.with_file(sandbox, "/project/out", "original")
  let directory = providers.directory(dirs)
  let assert Ok(_) = simplifile.create_directory_all(directory)
  let assert Ok(_) =
    simplifile.write(
      path.join(directory, "local.json"),
      "{\"provider\":\"ollama\",\"origin\":\"http://localhost:11434\",\"model\":\"local\"}",
    )
  let app = start_chat(dirs)
  assert app.runtime_context.role == None
  assert string.contains(screen_text(app, 80, 20), "user · local")
  assert write_as_agent(app, sandbox) == Ok("Ok({})")

  let #(app, _) = keys(app, ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let reply = llm_chat.Completion("", "Hello", [])
  let #(app, _) = app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  let before = chatting(app).chat
  let app = choose_role(app, "reader", sandbox)
  assert string.contains(screen_text(app, 80, 20), "reader · local")
  let assert #(_, [system.FetchStream(request, _), _]) =
    keys(app, ["?", "enter"])
  let assert Ok(body) = bit_array.to_string(request.body)
  assert string.contains(body, "Active role: reader")
  assert !string.contains(body, "Active role: user")
  assert string.contains(body, "\"name\":\"run\"")
  assert string.contains(body, "Hello")
  assert write_as_agent(app, sandbox)
    == Ok("Error(\"write_file denied by policy\")")

  let app = choose_role(app, "broken", sandbox)
  let assert Some(message) = chatting(app).notice
  assert string.contains(message, "broken.eyg")
  assert write_as_agent(app, sandbox)
    == Ok("Error(\"write_file denied by policy\")")
  assert chatting(app).chat.history == before.history
  assert chatting(app).chat.llm == before.llm

  let #(app, _) = keys(app, ["/", "p", "enter", "down", "enter"])
  assert chatting(app).chat.history == []
  assert write_as_agent(app, sandbox)
    == Ok("Error(\"write_file denied by policy\")")
  let app = choose_role(app, "user", sandbox)
  assert app.runtime_context.role == None
  assert write_as_agent(app, sandbox) == Ok("Ok({})")
  let assert #(_, [system.FetchStream(request, _), _]) =
    keys(app, ["?", "enter"])
  let assert Ok(body) = bit_array.to_string(request.body)
  assert string.contains(body, "Active role: user")
  assert !string.contains(body, "Active role: reader")
}

fn request_tool(app, code) {
  let #(app, _) = keys(app, ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let call = overlay_agent.run_code("call1", code)
  let reply = llm_chat.Completion("", "", [call])
  app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
}

fn module_reply(fetch, module) {
  let assert Ok(body) = bit_array.to_string(dag_json.to_block(module))
  respond(fetch, 200, body)
}

pub fn role_selection_waits_for_the_shells_pending_module_test() {
  use dirs, sandbox <- helpers.with_roles
  let module = ir.integer(3)
  let reference = "#" <> v1.to_string(helpers.cid_from_tree(module))
  let sandbox =
    sandbox.with_file(
      sandbox,
      path.join(roles.directory(dirs, None), "joined.eyg"),
      "let _ = " <> reference <> "
       let p = import \"shared/policy.eyg\"
       {colour: Green({}), policy: (_) -> { p.deny_all }}",
    )
  let assert #(app, [fetch]) = h.paste(start(app.Shell, dirs), reference)
  let app = choose_role(app, "joined", sandbox)
  assert roles.name(app.runtime_context.role) == "user"
  let reply = module_reply(fetch, module)
  let assert #(cancelled, []) = keys(app, ["esc"])
  let assert #(cancelled, []) = app.update(cancelled, reply)
  assert roles.name(cancelled.runtime_context.role) == "user"

  let assert #(app, [load]) = app.update(app, reply)
  let assert #(sandbox.Returned(loaded), _) = sandbox.run(load, sandbox)
  let assert #(app, []) = app.update(app, loaded)
  assert roles.name(app.runtime_context.role) == "joined"
  assert app.commands == None
}

pub fn agent_waits_for_shell_fetch_and_uses_the_checked_import_test() {
  let module = ir.integer(42)
  let reference = "#" <> v1.to_string(helpers.cid_from_tree(module))
  let #(app, _) = keys(new(), ["/", "s", "h", "enter"])
  let assert #(app, [fetch]) = input(app, backend.Paste(reference))
  let #(app, _) = keys(app, ["/", "c", "h", "enter"])
  let assert #(app, [read, _tick]) = request_tool(app, "import \"answer.eyg\"")
  let sandbox = sandbox.with_file(sandbox.sandbox(), "/answer.eyg", reference)
  let assert #(sandbox.Returned(read), _) = sandbox.run(read, sandbox)
  // The importer joins the existing fetch. It must not read the file again.
  let assert #(app, []) = app.update(app, read)
  let assert #(app, [run]) = app.update(app, module_reply(fetch, module))
  assert buffer.errors(app.shell.buffer) == []
  let assert system.Done(app.AgentTask(agent.Ran(_, code.Returned(result)))) =
    run
  assert result == Ok("42")
}

pub fn shell_reuses_agent_module_and_late_tool_reply_keeps_newer_fetch_test() {
  let first = ir.integer(1)
  let second = ir.integer(2)
  let a = helpers.cid_from_tree(first)
  let b = helpers.cid_from_tree(second)
  let reference = "#" <> v1.to_string(a)
  let assert #(app, [fetch, _tick]) = request_tool(new(), reference)
  let assert #(app, [system.Done(reply)]) =
    app.update(app, module_reply(fetch, first))
  let #(app, _) = keys(app, ["/", "s", "h", "enter"])
  let draft = "[" <> reference <> ", #" <> v1.to_string(b) <> "]"
  let assert #(app, [fetch]) = input(app, backend.Paste(draft))
  let assert #(app, []) = app.update(app, module_reply(fetch, second))
  let #(app, _) = app.update(app, reply)
  assert buffer.errors(app.shell.buffer) == []
  assert dict.has_key(app.execute_state.cache.modules, a)
  assert dict.has_key(app.execute_state.cache.modules, b)
}

pub fn cancelled_agent_lookup_still_populates_the_shared_cache_test() {
  let module = ir.integer(9)
  let cid = helpers.cid_from_tree(module)
  let assert #(app, [fetch, _tick]) =
    request_tool(new(), "#" <> v1.to_string(cid))
  let assert #(app, []) = keys(app, ["esc"])
  let assert #(app, []) = app.update(app, module_reply(fetch, module))
  assert chatting(app).performing == None
  assert dict.has_key(app.execute_state.cache.modules, cid)
}

pub fn missing_agent_package_returns_an_error_without_repeated_pulls_test() {
  let assert #(app, [system.Fetch(..), _tick]) = request_tool(new(), "@missing")
  let assert #(_, [system.Done(app.AgentTask(agent.Ran(_, step)))]) =
    app.update(app, app.CacheUpdated(cache.PullPackagesCompleted(Ok([]))))
  let assert code.Returned(Error(reason)) = step
  assert string.contains(reason, "missing")
}

pub fn agent_displays_output_after_the_policy_transforms_it_test() {
  let #(app, effects) = keys(new(), ["h", "i", "enter"])
  let assert [_completion, _tick] = effects
  let assert Some(ref) = chatting(app).performing
  assert string.contains(screen_text(app, 80, 20), "thinking…")

  let code =
    "let _ = perform StandardOut(\"out\")
!int_add(1, 2)"
  let call = overlay_agent.run_code("call1", code)
  let completion = llm_chat.Completion("", "Adding", [call])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(completion))))
  let assert [run, _tick] = effects
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "│ !int_add(1, 2)")
  assert string.contains(text, "running…")

  // What the code writes is shown under it while it runs.
  let assert #(sandbox.Returned(message), _) =
    sandbox.run(run, sandbox.sandbox())
  let assert app.AgentTask(agent.Ran(
    step: code.Wrote(text: "checked: out", ..),
    ..,
  )) = message
  let #(app, effects) = app.update(app, message)
  let assert [rest] = effects
  assert string.contains(
    screen_text(app, 80, 20),
    "│ !int_add(1, 2)\n  checked: out\n⠋ running…",
  )

  // The agent is given the value, the result follows the call it is for.
  let assert #(sandbox.Returned(message), _) =
    sandbox.run(rest, sandbox.sandbox())
  let assert app.AgentTask(agent.Ran(step: code.Returned(result: Ok("3")), ..)) =
    message
  let #(app, effects) = app.update(app, message)
  let assert [_completion, _tick] = effects
  let assert Some(ref) = chatting(app).performing
  assert string.contains(
    screen_text(app, 80, 20),
    "│ !int_add(1, 2)\n  checked: out\n└ 3",
  )

  let reply = llm_chat.Completion("", "It is 3", [])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  assert effects == []
  assert chatting(app).chat.status == chat.Ready
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "> hi")
  assert string.contains(text, "It is 3")
}

pub fn separate_logs_for_calls_without_provider_ids_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let completion =
    llm_chat.Completion("", "", [
      overlay_agent.run_code("", "let _ = perform StandardOut(\"a\") 1"),
      overlay_agent.run_code("", "let _ = perform StandardOut(\"b\") 2"),
    ])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(completion))))
  let #(app, _) =
    list.fold([1, 2], #(app, effects), fn(acc, _) {
      let assert #(app, [run, _tick]) = acc
      let assert #(sandbox.Returned(written), _) =
        sandbox.run(run, sandbox.sandbox())
      let assert #(app, [rest]) = app.update(app, written)
      let assert #(sandbox.Returned(returned), _) =
        sandbox.run(rest, sandbox.sandbox())
      app.update(app, returned)
    })
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "  checked: a\n└ 1")
  assert string.contains(text, "  checked: b\n└ 2")
}

pub fn escape_stops_the_agent_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let #(app, effects) = keys(app, ["esc"])
  assert effects == []
  assert chatting(app).chat.status == chat.Ready
  assert chatting(app).performing == None
  assert string.contains(screen_text(app, 80, 20), "■ stopped")

  // The reply that was being waited for is ignored.
  let reply = llm_chat.Completion("", "late", [])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  assert effects == []
  assert !string.contains(screen_text(app, 80, 20), "late")
}

pub fn the_end_of_a_stopped_reply_is_ignored_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(old) = chatting(app).performing
  let #(app, _) = keys(app, ["esc", "a", "g", "a", "i", "n", "enter"])
  let assert Some(ref) = chatting(app).performing
  assert ref != old
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Streamed(old, Ok(None))))
  assert effects == []
  assert chatting(app).performing == Some(ref)
  assert string.contains(screen_text(app, 80, 20), "thinking…")
}

pub fn failed_reply_is_retried_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let #(app, _) =
    app.update(app, app.AgentTask(agent.Thought(ref, Error("offline"))))
  assert string.contains(screen_text(app, 80, 20), "offline")
  let #(app, effects) = keys(app, ["ctrl+r"])
  let assert [_completion, _tick] = effects
  let assert chat.Running(..) = chatting(app).chat.status
}

pub fn message_sent_while_running_steers_the_agent_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let #(app, effects) = keys(app, ["s", "o", "enter"])
  assert effects == []
  assert chat.steering(chatting(app).chat) == ["so"]
  assert string.contains(screen_text(app, 80, 20), "> so")
}

pub fn the_time_taken_is_shown_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let app =
    list.repeat(Nil, 12)
    |> list.fold(app, fn(app, _) {
      let #(app, effects) = app.update(app, app.AgentTask(agent.Tick(ref)))
      let assert [_tick] = effects
      app
    })
  assert string.contains(screen_text(app, 80, 20), "thinking… 1s")
  // Ticks stop with the action.
  let #(app, _) =
    app.update(app, app.AgentTask(agent.Thought(ref, Error("offline"))))
  let #(_, effects) = app.update(app, app.AgentTask(agent.Tick(ref)))
  assert effects == []
}

pub fn long_messages_wrap_between_words_test() {
  let words = list.repeat("word", 30) |> string.join(" ")
  let #(app, _) =
    keys(new(), string.to_graphemes(words) |> list.append(["enter"]))
  let lines = string.split(screen_text(app, 40, 20), "\n")
  // Wrapped lines of the message are indented under its prompt.
  assert list.contains(lines, "> word word word word word word word")
  assert list.contains(lines, "  word word word word word word word")
}

pub fn every_line_of_a_notice_is_shown_test() {
  let app = new()
  let current =
    agent.Agent(..chatting(app), notice: Some("error: broken\nhint: fix it"))
  let app = app.App(..app, agent: app.Active(current))
  let lines = string.split(screen_text(app, 40, 20), "\n")
  assert list.contains(lines, "■ error: broken")
  assert list.contains(lines, "  hint: fix it")
}

fn respond(effect, status, body) {
  let response = response.new(status) |> response.set_body(<<body:utf8>>)
  let assert #(sandbox.Returned(message), _) =
    sandbox.run(effect, sandbox.save_and_return(sandbox.sandbox(), response))
  message
}

fn content(text) {
  "data: {\"choices\":[{\"delta\":{\"content\":\"" <> text <> "\"}}]}\n"
}

fn usage(input, output) {
  "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":"
  <> int.to_string(input)
  <> ",\"completion_tokens\":"
  <> int.to_string(output)
  <> "}}\n"
}

fn finish_stream(app, effect, events) {
  let assert #(app, [read]) =
    app.update(app, respond(effect, 200, events <> "data: [DONE]\n"))
  let assert #(app, [read]) = app.update(app, respond(read, 200, ""))
  app.update(app, respond(read, 200, ""))
}

pub fn the_reply_is_shown_as_it_is_streamed_test() {
  let #(app, effects) = keys(new(), ["h", "i", "enter"])
  let assert [completion, _tick] = effects
  let message =
    respond(
      completion,
      200,
      content("Hello") <> content(" there") <> "data: [DONE]\n",
    )
  let assert app.AgentTask(agent.Streaming(..)) = message
  let #(app, effects) = app.update(app, message)
  let assert [read] = effects

  let message = respond(read, 200, "")
  let assert app.AgentTask(agent.Streamed(chunk: Ok(Some(_)), ..)) = message
  let #(app, effects) = app.update(app, message)
  let assert [read] = effects
  // The reply so far is shown while the agent is thinking.
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "Hello there\n⠋ thinking…")
  let assert chat.Running(..) = chatting(app).chat.status

  let message = respond(read, 200, "")
  let assert app.AgentTask(agent.Streamed(chunk: Ok(None), ..)) = message
  let #(app, effects) = app.update(app, message)
  assert effects == []
  assert chatting(app).chat.status == chat.Ready
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "Hello there")
  assert !string.contains(text, "thinking…")
}

pub fn a_rejected_request_fails_the_reply_test() {
  let #(app, effects) = keys(new(), ["h", "i", "enter"])
  let assert [completion, _tick] = effects
  let #(app, effects) = app.update(app, respond(completion, 401, ""))
  assert effects == []
  let assert chat.Failed(..) = chatting(app).chat.status
  assert string.contains(
    screen_text(app, 80, 20),
    "✘ Provider rejected the API token (401).",
  )
}

pub fn compaction_uses_the_latest_input_and_output_tokens_test() {
  let app = with_limits([#("contextTokens", 100)])
  let assert #(app, [first, _]) = keys(app, ["a", "enter"])
  let assert #(app, []) =
    finish_stream(app, first, content("one") <> usage(60, 5))
  let assert #(app, [second, _]) = keys(app, ["b", "enter"])
  let assert #(app, []) =
    finish_stream(app, second, content("two") <> usage(90, 9))
  // The context has used 164 tokens, but the latest context is only 99.
  let assert #(app, [third, _]) = keys(app, ["c", "enter"])
  assert chatting(app).compacting == None
  let assert #(app, []) =
    finish_stream(app, third, content("three") <> usage(90, 10))
  let assert #(app, [summary, _]) = keys(app, ["d", "enter"])
  let assert Some(_) = chatting(app).compacting
  let assert #(app, [resumed, _]) =
    finish_stream(app, summary, content("recap") <> usage(110, 8))
  // The footer's context resets until the resumed reply arrives.
  assert chatting(app).context_tokens == 0
  assert chatting(app).omitted == 6

  // Retrying the resumed request must not summarize the same history again.
  let assert #(app, []) = app.update(app, respond(resumed, 401, ""))
  let assert #(app, [retry, _]) = keys(app, ["ctrl+r"])
  assert chatting(app).compacting == None
  let assert #(app, []) =
    finish_stream(app, retry, content("four") <> usage(40, 5))
  assert string.contains(screen_text(app, 80, 20), "45/100 context")
  let assert #(app, [_, _]) = keys(app, ["e", "enter"])
  assert chatting(app).compacting == None
}

pub fn large_requests_without_usage_do_not_trigger_compaction_test() {
  let assert #(app, [first, _]) = keys(new(), ["a", "enter"])
  let old = string.repeat("old", 33_000)
  let assert #(app, []) = finish_stream(app, first, content(old))
  let assert #(app, [system.FetchStream(req, _), _]) = keys(app, ["b", "enter"])
  assert chatting(app).compacting == None
  let assert Ok(text) = bit_array.to_string(req.body)
  assert string.contains(text, old)
}

pub fn failed_compaction_can_be_retried_before_resuming_test() {
  let assert #(app, [first, _]) = keys(new(), ["h", "i", "enter"])
  let assert #(app, []) =
    finish_stream(app, first, content("earlier reply") <> usage(499_900, 100))
  let history = chatting(app).chat.history
  let assert #(app, [system.FetchStream(summary, _) as effect, _]) =
    keys(app, ["n", "e", "x", "t", "enter"])
  let assert Ok(text) = bit_array.to_string(summary.body)
  assert string.contains(text, "earlier reply")
  assert !string.contains(text, "\"tools\"")
  // The provider can still run out of output tokens before finishing.
  let truncated =
    "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"},\"finish_reason\":\"length\"}]}\n"
  let assert #(reading, [read]) =
    app.update(app, respond(effect, 200, truncated))
  let assert #(failed, []) = app.update(reading, respond(read, 200, ""))
  let assert chat.Failed(reason: "Incomplete reply: length", ..) =
    chatting(failed).chat.status
  assert chatting(failed).omitted == 0

  let assert #(app, [retry, _]) = keys(failed, ["ctrl+r"])
  let assert Some(_) = chatting(app).compacting
  let assert #(app, [system.FetchStream(request, _), _]) =
    finish_stream(app, retry, content("previous work"))
  let assert Ok(text) = bit_array.to_string(request.body)
  assert string.contains(text, "previous work")
  assert string.contains(text, "next")
  assert !string.contains(text, "earlier reply")
  assert chatting(app).chat.history == history
}

fn tool_result(app, effect, id, tokens, result) {
  let call =
    "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\""
    <> id
    <> "\",\"function\":{\"name\":\"run\",\"arguments\":\"{\\\"code\\\":\\\"123\\\"}\"}}]}}]}\n"
  let assert #(app, [_, _]) = finish_stream(app, effect, call <> tokens)
  let assert Some(ref) = chatting(app).performing
  let done = code.Returned(Ok(result))
  app.update(app, app.AgentTask(agent.Ran(ref, done)))
}

pub fn compaction_keeps_the_current_tool_batch_test() {
  let assert #(app, [first, _]) = keys(new(), ["g", "o", "enter"])
  let assert #(app, [second, _]) =
    tool_result(app, first, "old-call", usage(499_989, 10), "old result")
  let #(app, _) =
    tool_result(app, second, "new-call", usage(499_999, 10), "new result")
  let assert Some(ref) = chatting(app).performing
  let reply = llm_chat.Completion("", "first batch done", [])
  let assert #(_, [system.FetchStream(request, _), _]) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  let assert Ok(text) = bit_array.to_string(request.body)
  assert string.contains(text, "first batch done")
  assert string.contains(text, "new-call")
  assert string.contains(text, "new result")
  assert !string.contains(text, "old-call")
}

pub fn a_follow_up_is_sent_after_the_reply_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let #(app, effects) = keys(app, ["t", "h", "e", "n", "tab"])
  assert effects == []
  assert chat.follow_ups(chatting(app).chat) == ["then"]
  let text = screen_text(app, 80, 20)
  assert string.contains(text, "after this reply\n> then")
  assert string.contains(text, "tab follow up")

  // The agent would stop, it is sent the follow up instead.
  let reply = llm_chat.Completion("", "Hi", [])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(reply))))
  let assert [_completion, _tick] = effects
  assert chat.follow_ups(chatting(app).chat) == []
  let assert chat.Running(..) = chatting(app).chat.status
}

fn run_code(source) {
  let #(context, state) = context()
  let assert #(sandbox.Returned(step), _) =
    h.run(context, source, state)
    |> sandbox.run(sandbox.sandbox())
  step
}

pub fn agent_has_no_implicit_context_test() {
  let assert code.Returned(result: Error(reason)) = run_code("context")
  assert string.contains(reason, "missing variable 'context'")
}

pub fn agent_respects_a_mocked_file_write_test() {
  let assert code.Returned(result: Ok(text)) =
    run_code(
      "perform WriteFile({path: \"out\", contents: !string_to_binary(\"data\")})",
    )
  assert string.contains(text, "writes disabled")
}

pub fn the_code_has_no_standard_input_test() {
  let assert code.Returned(result: Ok(text)) =
    run_code("perform StandardIn({})")
  assert string.contains(text, "There is no standard input")
}

pub fn exiting_ends_the_code_not_the_tui_test() {
  let assert code.Returned(result: Error("Exited with status 3")) =
    run_code("let _ = perform Exit(3)\n1")
}

pub fn stopping_the_agent_stops_its_code_test() {
  let #(app, _) = keys(new(), ["h", "i", "enter"])
  let assert Some(ref) = chatting(app).performing
  let call = overlay_agent.run_code("call1", "perform StandardOut(\"out\")")
  let completion = llm_chat.Completion("", "", [call])
  let #(app, effects) =
    app.update(app, app.AgentTask(agent.Thought(ref, Ok(completion))))
  let assert [run, _tick] = effects
  let assert #(sandbox.Returned(message), _) =
    sandbox.run(run, sandbox.sandbox())
  let #(app, _) = keys(app, ["esc"])
  // The rest of the code is not run.
  let #(_, effects) = app.update(app, message)
  assert effects == []
}
