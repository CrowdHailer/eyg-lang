import cloud/beam/box_session
import cloud/compute/execute
import cloud/helpers
import envoy
import eyg/hub/cache
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/erlang/process
import gleam/string
import ogre/origin
import simplifile
import touch_grass/screen
import touch_grass/source
import unixfs/mfs

fn run(code, policy) {
  let state =
    execute.State(
      origin.https("eyg.test"),
      cache.ready(),
      dict.new(),
      helpers.context().blobs,
    )
  let assert #(Ok(policy), state) =
    execute.load_policy(policy, source.Host("policy.eyg"), state)
  execute.run(code, state, policy, mfs.Directory([]), fn(_) { Nil })
}

pub fn separate_gates_test() {
  let assert Ok(policy) = simplifile.read("policy.eyg")
  let denied =
    policy
    |> string.replace(
      "screen_capture: pass",
      "screen_capture: (_) -> { Mock(Error(\"no pixels\")) }",
    )
    |> string.replace(
      "screen_input: pass",
      "screen_input: (_) -> { Mock(Error(\"no keys\")) }",
    )
  let capture = "perform Screen(Capture({}))"
  let input = "perform Screen(Type(\"hello\"))"
  assert run(capture, denied).0 == Ok("Error(\"no pixels\")")
  assert run(input, denied).0 == Ok("Error(\"no keys\")")
  // A policy pass cannot grant a capability disabled on this host.
  case envoy.get("EYG_SCREEN_CAPTURE") {
    Ok("1") -> Nil
    _ -> {
      assert run(capture, policy).0 == Ok("Error(\"Screen capture denied\")")
    }
  }
  case envoy.get("EYG_SCREEN_INPUT") {
    Ok("1") -> Nil
    _ -> {
      assert run(input, policy).0 == Ok("Error(\"Screen input denied\")")
    }
  }
}

const position =
  "customer.style='position:fixed;left:10px;top:80px;width:250px;height:100px';"

fn fixture(run_case) {
  case
    envoy.get("EYG_BROWSER_FIXTURE"),
    envoy.get("EYG_SCREEN_CAPTURE"),
    envoy.get("EYG_SCREEN_INPUT")
  {
    Ok("1"), Ok("1"), Ok("1") -> run_case()
    _, _, _ -> Nil
  }
}

pub fn chromium_test() {
  use <- fixture
  let assert Ok(policy) = simplifile.read("policy.eyg")
  let code = "
    let check = match {
      Ok(value) -> { value }
      Error(reason) -> { !never(perform Abort(reason)) }
    }
    handle Abort((reason, _) -> { reason }, (_) -> {
      let _ = check(perform Browser(Navigate(\"http://1.1.1.1/\")))
      let setup = \"" <> position <> " customer.onclick=e=>window.aligned=e.clientY>=100&&e.clientY<=180; customer.onkeydown=e=>{if(e.key==='Enter') document.body.style.background='red'}; true\"
      let _ = check(perform Browser(Evaluate(setup)))
      let _ = perform Sleep(250)
      let _ = check(perform Screen(Move({x: 90, y: 220})))
      let click = check(perform Screen(Click({x: 90, y: 220})))
      let _ = perform StandardOut(!int_to_string(!binary_size(click.content)))
      let _ = check(perform Screen(Type(\"Screen 42\")))
      let _ = check(perform Screen(Press(\"Enter\")))
      let _ = perform Sleep(250)
      let frame = check(perform Screen(Capture({})))
      let _ = perform StandardOut(!int_to_string(frame.width))
      let _ = perform StandardOut(!int_to_string(frame.height))
      check(perform Browser(Evaluate(\"[customer.value,document.body.style.background,!!window.aligned]\"))).text
    })"
  let #(result, _, _, output) = run(code, policy)
  assert result == Ok("[\"Screen 42\",\"red\",true]")
  assert output == ["720", "1280", "0"]
}

fn send(session, action) {
  let assert Ok(v.Tagged("Ok", result)) = box_session.send(session, action)
  result
}

fn command(action) {
  box_session.Screen(action)
}

fn open_box(box, colour) {
  let session = box_session.start_box("org", box)
  let _ =
    send(
      session,
      box_session.Browser(v.Tagged("Navigate", v.String("http://1.1.1.1/"))),
    )
  let style = position <> " document.body.style.background='" <> colour <> "'"
  let _ =
    send(session, box_session.Browser(v.Tagged("Evaluate", v.String(style))))
  session
}

fn capture(session) {
  let frame = send(session, command(screen.Capture))
  let assert Ok(<<137, 80, 78, 71, 13, 10, 26, 10, _:bytes>> as png) =
    cast.field("content", cast.as_binary, frame)
  png
}

fn type_into(session, text) {
  let _ = send(session, command(screen.Click(90, 220)))
  let _ = send(session, command(screen.Type(text)))
  Nil
}

fn value(session) {
  let page =
    send(
      session,
      box_session.Browser(v.Tagged("Evaluate", v.String("customer.value"))),
    )
  let assert Ok(text) = cast.field("text", cast.as_string, page)
  text
}

pub fn isolated_boxes_test() {
  use <- fixture
  let first = open_box("first", "red")
  // Attempt this while a second browser slot is still available.
  let overlap = box_session.start_box("org", "first")
  let assert Error(_) = box_session.screen(overlap, screen.Capture)
  box_session.close(overlap)

  let second = open_box("second", "blue")
  process.sleep(250)
  assert capture(first) != capture(second)
  type_into(first, "One")
  type_into(second, "Two")
  process.sleep(250)
  assert value(first) == "\"One\""
  assert value(second) == "\"Two\""
  box_session.close(first)
  let replacement = box_session.start_box("org", "first")
  let _ = capture(replacement)
  box_session.close(replacement)
  box_session.close(second)
}
