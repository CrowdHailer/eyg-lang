import cloud/access/policy as box_policy
import cloud/beam/box_session
import cloud/box/browser
import cloud/compute
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/execute
import cloud/compute/platform
import cloud/compute/resources
import cloud/helpers
import cloud/overlay
import cloud/storage/data/terminals
import cloud/trigger
import envoy
import eyg/analysis/type_/isomorphic as t
import eyg/hub/cache
import eyg/interpreter/value as v
import gleam/dict
import gleam/erlang/process
import gleam/http/response
import gleam/list
import gleam/option.{Some}
import gleam/otp/actor
import gleam/string
import ogre/origin
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import simplifile
import touch_grass/harness/computer
import touch_grass/source
import unixfs/mfs

fn runtime(gate) {
  let state =
    execute.State(
      origin.https("eyg.test"),
      cache.ready(),
      dict.new(),
      helpers.context().blobs,
    )
  let assert Ok(code) = simplifile.read("policy.eyg")
  let assert #(Ok(policy), state) =
    execute.load_policy(
      string.replace(code, "browser: pass", "browser: " <> gate),
      source.Host("policy.eyg"),
      state,
    )
  #(state, policy, mfs.Directory([]))
}

fn silent(_) {
  Nil
}

const page_title =
  "match perform Browser(PageInfo({})) {
  Ok(page) -> { page.title }
  Error(reason) -> { reason }
}"

pub fn policy_mock_applies_to_code_tools_and_triggers_test() {
  let #(state, policy, root) = runtime("(_) -> { Mock(Error(\"denied\")) }")
  assert execute.run(page_title, state, policy, root, silent).0 == Ok("denied")
  let assert #(Ok(Some(v.String("denied"))), _, _, _) =
    execute.run_tool(page_title, state, policy, root, silent, fn(_) {
      panic as "Mock reached the worker"
    })

  let handler = "(_) -> { perform StandardOut(" <> page_title <> ") }"
  let assert Ok(#([checked], state)) =
    trigger.prepare([#("test", handler)], t.unit, state)
  let output = process.new_subject()
  let assert #(Ok(Nil), _, _) =
    execute.call(checked, v.unit(), state, policy, root, process.send(output, _))
  assert process.receive(output, 0) == Ok(execute.StandardOut("denied"))
}

pub fn policy_rewrites_before_worker_and_browser_files_use_box_storage_test() {
  let #(state, policy, root) =
    runtime(
      "(action) -> {
        match action {
          Navigate(_) -> { Pass(Navigate(\"https://allowed.test\")) }
          | (_) -> { Pass(action) }
        }
      }",
    )
  let send = fn(action) {
    let assert box_session.Browser(request) = action
    let record = fn(fields) { v.Record(dict.from_list(fields)) }
    let fields = case request {
      v.Tagged("Navigate", v.String("https://allowed.test")) -> [
        #("title", v.String("Index")),
      ]
      v.Tagged("ReadTree", v.Tagged("Interactive", _)) -> [
        #("refs", v.LinkedList([record([#("ref", v.String("e1"))])])),
      ]
      v.Tagged("Download", v.Tagged("Ref", v.String("e1"))) -> [
        #(
          "file",
          record([
            #("name", v.String("result.bin")),
            #("content", v.Binary(<<0, 255>>)),
          ]),
        ),
      ]
      _ -> panic as "Unexpected command"
    }
    Ok(v.ok(record(fields)))
  }
  let code =
    "
    let _ = match perform Browser(Navigate(\"https://other.test\")) {
      Ok(page) -> { perform StandardOut(page.title) }
    }
    let page = match perform Browser(ReadTree(Interactive({}))) {
      Ok(page) -> { page }
    }
    let target = match !list_pop(page.refs) { Ok(items) -> { items.head.ref } }
    let file = match perform Browser(Download(Ref(target))) {
      Ok(page) -> { page.file }
    }
    perform WriteFile({path: file.name, contents: file.content})"
  let assert #(Ok(Some(value)), state, changed, ["Index"]) =
    execute.run_tool(code, state, policy, root, silent, send)
  assert value == v.ok(v.unit())
  let assert Ok(path) = mfs.path("/result.bin")
  assert execute.files(mfs.read(changed, path), state) == Ok(Ok(<<0, 255>>))
}

pub fn worker_failures_resume_as_eyg_errors_test() {
  let #(state, policy, root) = runtime("pass")
  list.each(
    [
      #(Error("timeout"), "timeout"),
      #(Ok(v.error(v.String("closed tab"))), "closed tab"),
      #(Ok(v.unit()), "Invalid session response"),
    ],
    fn(example) {
      let #(response, expected) = example
      let assert #(Ok(Some(v.String(reason))), _, unchanged, []) =
        execute.run_tool(page_title, state, policy, root, silent, fn(_) {
          response
        })
      assert reason == expected
      assert unchanged == root
    },
  )
}

pub fn invalid_commands_never_reach_the_worker_test() {
  let #(state, policy, root) = runtime("pass")
  list.each(["Click(1)", "Other({})"], fn(command) {
    let code = "let _ = perform Browser(" <> command <> ") {}"
    let assert Error(_) =
      trigger.prepare([#("bad", "(_) -> { " <> code <> " }")], t.unit, state)
    let assert #(Error(_), _, _, _) =
      execute.run_tool(code, state, policy, root, silent, fn(_) {
        panic as "Invalid command sent"
      })
  })
}

pub fn overlay_advertises_the_cloud_only_interface_test() {
  let #(state, policy, _) = runtime("pass")
  assert string.contains(
    overlay.system_prompt(state.origin, policy),
    agent.describe_effect(browser.interface()),
  )
  assert !list.any(computer.effects(), fn(effect) { effect.name == "Browser" })
}

// CI supplies sandboxed Chromium for this complete round trip.
pub fn chromium_test() {
  case envoy.get("EYG_CHROMIUM") {
    Error(_) -> Nil
    Ok(_) -> {
      let #(state, policy, root) = runtime("pass")
      let code =
        "
        let _ = match perform Browser(Navigate(\"file:///forbidden\")) {
          Error(reason) -> { perform StandardOut(reason) }
        }
        match perform Browser(Screenshot({})) {
          Ok(page) -> {
            perform WriteFile({path: page.file.name, contents: page.file.content})
          }
          Error(reason) -> { Error(reason) }
        }"
      let #(outcome, state, changed, output) =
        execute.run(code, state, policy, root, silent)
      assert outcome == Ok("Ok({})")
      let assert [reason] = output
      assert string.contains(reason, "HTTP")
      let assert Ok(path) = mfs.path("/screenshot.png")
      let assert Ok(Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bits>>)) =
        execute.files(mfs.read(changed, path), state)
      Nil
    }
  }
}

// eyg-fixture runs this suite with a private HTTP gateway, serving a local
// order form for 1.1.1.1 and detecting leaked subresource or redirect traffic.
pub fn browser_fixture_test() {
  case envoy.get("EYG_BROWSER_FIXTURE") {
    Ok("1") -> {
      let assert Ok("http://127.0.0.1:" <> _) = envoy.get("EYG_BROWSER_PROXY")
      let #(state, policy, root) = runtime("pass")
      let assert Ok(bytes) =
        simplifile.read_bits("../wasi_runner/fixtures/echo.wasm")
      let assert Ok(path) = mfs.path("/echo.wasm")
      let assert Ok(Ok(root)) =
        execute.files(compute.write(root, path, bytes), state)
      // Pass one frame through WASI, then query the same browser session.
      let code =
        "
        let check = match {
          Ok(value) -> { value }
          Error(reason) -> { !never(perform Abort(reason)) }
        }
        handle Abort((reason, _) -> { reason }, (_) -> {
          let _ = check(perform Browser(Navigate(\"http://1.1.1.1/\")))
          let tree = check(perform Browser(ReadTree(Interactive({}))))
          let button = match !list_pop(tree.refs) {
            Ok({head}) -> { head.ref }
            Error(_) -> { !never(perform Abort(\"No interactive elements\")) }
          }
          let _ = check(perform Browser(Fill({target: Css(\"#customer\"), text: \"Sam\"})))
          let _ = check(perform Browser(Click(Ref(button))))
          let file = check(perform Browser(Download(Css(\"a\")))).file
          let _ = check(perform WriteFile({path: file.name, contents: file.content}))
          let content = check(perform ReadFile({path: file.name, offset: 0, limit: 4}))
          let _ = check(perform Browser(Upload({target: Css(\"#upload\"), name: file.name, content})))
          let shot = check(perform Browser(Screenshot({}))).file
          let _ = check(perform WriteFile({path: shot.name, contents: shot.content}))
          let echoed = check(perform WasiExec({
            module: check(perform ReadFile({path: \"/echo.wasm\", offset: 0, limit: 33554433})), arguments: [],
            directory: \"/\", stdin: shot.content
          }))
          let _ = check(perform WriteFile({path: \"header\", contents: echoed.stdout}))
          let js = \"upload.files[0].arrayBuffer().then(b => [document.title, document.querySelector('output').innerText, [...new Uint8Array(b)]])\"
          check(perform Browser(Evaluate(js))).text
        })"
      let #(outcome, state, changed, _) =
        execute.run(code, state, policy, root, silent)
      assert outcome == Ok("[\"Order\",\"Sam chose Apple\",[0,255,1]]")
      let assert Ok(binary) = mfs.path("/binary.dat")
      assert execute.files(mfs.read(changed, binary), state)
        == Ok(Ok(<<0, 255, 1>>))
      let assert Ok(header) = mfs.path("/header")
      let assert Ok(Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bytes-size(56)>>)) =
        execute.files(mfs.read(changed, header), state)
      let assert Ok(image) = mfs.path("/screenshot.png")
      let assert Ok(Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bits>>)) =
        execute.files(mfs.read(changed, image), state)
      Nil
    }
    _ -> Nil
  }
}

pub fn overlay_returns_screenshot_as_image_test() {
  case envoy.get("EYG_CHROMIUM") {
    Error(_) -> Nil
    Ok(_) -> {
      let #(state, policy, root) = runtime("pass")
      let llm = provider.Llm(provider.Ollama(ollama.local()), "test")
      let config = overlay.setup(llm)
      let completions = process.new_subject()
      process.send(
        completions,
        "{
        \"message\":{\"content\":\"\",\"tool_calls\":[{\"function\":{
          \"name\":\"run\",
          \"arguments\":{\"code\":\"match perform Browser(Screenshot({})) { Ok(page) -> { page.file.content } }\"}
        }}]}}",
      )
      process.send(completions, "{\"message\":{\"content\":\"done\"}}")
      let session =
        overlay.Session(..config, fetch: fn(_) {
          let assert Ok(message) = process.receive(completions, 0)
          Ok(response.Response(200, [], <<message:utf8>>))
        })
      let #(history, _, _) =
        overlay.inner_loop(session, state, policy, [], root, silent)
      let assert [_, chat.ToolResultMessage(_, "PNG image", [image]), _] =
        history
      assert string.starts_with(image, "iVBORw0KGgo")
    }
  }
}

pub fn terminal_browser_policy_before_worker_test() {
  let assert Ok(code) = simplifile.read("policy.eyg")
  let dispatch = fn(source) {
    let scope = resources.from_policy(source, helpers.context(), helpers.hub())
    resources.dispatch(
      scope,
      "Browser",
      v.Tagged("PageInfo", v.unit()),
      source.Location(source.Inline, source.Json),
    )
  }
  let check = fn(rule) {
    dispatch(Ok(string.replace(code, "browser: pass", "browser: " <> rule)))
  }
  assert dispatch(Error("missing policy"))
    == Ok(platform.Resume(v.error(v.String("Browser policy unavailable"))))
  assert check("(_) -> { Mock(Error(\"denied\")) }")
    == Ok(platform.Resume(v.error(v.String("denied"))))
  let assert Ok(platform.Wait(terminals.SessionCommand(Some(box_session.Browser(
    request,
  ))))) = check("(_) -> { Pass(Navigate(\"https://example.com\")) }")
  assert request == v.Tagged("Navigate", v.String("https://example.com"))
  assert check("123")
    == Ok(platform.Resume(v.error(v.String("Browser policy unavailable"))))
}

pub fn named_terminal_browser_access_requires_a_gate_test() {
  let context = helpers.context()
  let assert Ok(home) = compute.create_named_box(context, "home")
  let assert Ok(path) = mfs.path("/_box/policies/example")
  let assert Ok(source) = simplifile.read("policy.eyg")
  let load = fn(field) {
    let code = string.replace(source, "browser: pass,", field)
    let assert Ok(_) =
      box.edit_file_latest(
        context,
        helpers.hub(),
        home.id,
        compute.write(_, path, <<code:utf8>>),
      )
    let assert Ok(policy) = box_policy.load_policy(context, home.id, "example")
    policy
  }
  let legacy = load("")
  assert dict.has_key(legacy, "ReadFile")
  assert !dict.has_key(legacy, "Browser")

  let policy = load("browser: (_) -> { Mock(Error(\"denied by box\")) },")
  let assert Ok(actor.Started(data: worker, ..)) =
    ephemeral.start("terminal", home.id, context, helpers.hub(), policy)
  let run = fn(code) {
    let assert Ok(_) =
      process.call(worker, 5000, ephemeral.SubmitCode(_, 0, code))
    let assert Some(ephemeral.Turn(_, Some(outcome))) =
      process.call(worker, 5000, ephemeral.Wait)
    outcome
  }
  assert run(page_title) == Ok("denied by box")
  let exec =
    "perform Exec({program: \"node\", arguments: [\"--version\"], directory: \".\", environment: []})"
  assert run(exec) == Ok("Error(\"Exec is unavailable\")")
}
