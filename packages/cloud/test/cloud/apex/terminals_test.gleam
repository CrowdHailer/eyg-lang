import cloud/access
import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/compute/ephemeral.{Turn}
import cloud/helpers
import cloud/identity
import envoy
import gleam/erlang/process
import gleam/option.{None, Some}
import multiformats/cid/v1
import ogre/operation

fn member(conn) {
  let identity.Session(user, token) = helpers.user(conn)
  let assert Ok(Nil) =
    access.create_organisation(conn, helpers.organisation("org"), user)
  token
}

fn box(context, token, name) {
  let assert Ok(box) =
    client.create_box_operation(token, name)
    |> helpers.dispatch(context)
    |> client.create_box_response
  box.id
}

pub fn access_to_a_running_terminal_is_scoped_to_its_organisation_test() {
  let context = helpers.apex_context()
  let send = helpers.dispatch(_, context)
  let owner = member(context.conn)
  let other = member(context.conn)
  let home = box(context, owner, "home")
  let second = box(context, owner, "second")
  let assert Ok(schema.Terminal(id:, box: attached, cursor:)) =
    send(client.attach_terminal_operation(owner, home))
    |> client.attach_terminal_response
  assert home == attached
  assert Ok(schema.Terminals([id]))
    == send(client.list_terminals_operation(owner, home))
    |> client.list_terminals_response
  assert Ok(schema.Terminals([]))
    == send(client.list_terminals_operation(owner, second))
    |> client.list_terminals_response
  assert Ok(schema.Terminals([]))
    == send(client.list_terminals_operation(other, home))
    |> client.list_terminals_response
  assert 404 == send(client.attach_terminal_operation(other, home)).status

  assert Ok(Nil)
    == send(client.submit_operation(owner, id, cursor, "perform Sleep(5000)"))
    |> client.submit_response
  assert 404 == send(client.get_terminal_operation(other, id)).status
  assert 404 == send(client.get_turns_operation(other, id, 0)).status
  assert 404 == send(client.submit_operation(other, id, cursor, "1")).status
  assert 404 == send(client.halt_terminal_operation(other, id)).status

  let status = fn() {
    send(client.get_terminal_operation(owner, id))
    |> client.get_terminal_response
  }
  assert Ok(schema.TerminalStatus(True, cursor)) == status()
  assert Error("409: Terminal is busy")
    == send(client.submit_operation(owner, id, cursor, "1"))
    |> client.submit_response
  assert Ok(Nil)
    == send(client.halt_terminal_operation(owner, id))
    |> client.halt_terminal_response
  assert Ok(schema.TerminalStatus(False, cursor)) == status()
  assert Ok(Nil)
    == send(client.submit_operation(owner, id, cursor, "1"))
    |> client.submit_response
}

pub fn poll_turns_from_the_first_unfinished_offset_test() {
  let context = helpers.apex_context()
  let send = helpers.dispatch(_, context)
  let member = member(context.conn)
  let assert Ok(schema.Terminal(id:, cursor:, ..)) =
    send(client.attach_terminal_operation(member, box(context, member, "home")))
    |> client.attach_terminal_response
  let request = client.get_turns_operation(member, id, _)
  let turns = fn(offset) { send(request(offset)) |> client.get_turns_response }
  let submit = fn(code) {
    send(client.submit_operation(member, id, cursor, code)).status
  }

  assert Ok([]) == turns(0)
  assert 422 == submit("missing_variable")
  assert 202 == submit("let x = 2")
  let code = "!int_add(x, 3)"
  assert 202 == submit(code)
  let sleep = "perform Sleep(5000)"
  assert 202 == submit(sleep)
  let pending = Turn(sleep, None)
  let completed = Turn(code, Some(Ok("5")))
  assert Ok([Turn("let x = 2", Some(Ok(""))), completed, pending])
    == send(operation.set_query(request(0), [])) |> client.get_turns_response
  assert Ok([completed, pending]) == turns(1)
  assert Ok([pending]) == turns(2)
  assert Ok([]) == turns(3)

  assert 204 == send(client.halt_terminal_operation(member, id)).status
  assert Ok([Turn(sleep, Some(Error("halted")))]) == turns(2)
  assert Ok([]) == turns(10)
  assert 400 == send(request(-1)).status
  assert 400
    == send(operation.set_query(request(0), [#("offset", "bad")])).status
}

pub fn terminal_request_errors_test() {
  let context = helpers.apex_context()
  let send = helpers.dispatch(_, context)
  let token = member(context.conn)
  let assert Ok(schema.Terminal(id:, cursor:, ..)) =
    send(client.attach_terminal_operation(token, box(context, token, "home")))
    |> client.attach_terminal_response
  assert 401 == send(operation.get("/terminals/" <> id)).status
  assert 404 == send(client.get_terminal_operation(token, "missing")).status
  let submit = client.submit_operation(token, id, cursor, _)
  assert 400 == send(operation.set_body(submit("1"), <<"{}">>)).status
  assert 422 == send(submit("let =")).status
  assert 422 == send(submit("missing_variable")).status
  assert 422 == send(submit("perform Browser(Click(1))")).status
}

fn await_turn(turns, attempts) {
  let assert Ok([Turn(_, outcome)]) = turns()
  case outcome {
    Some(result) -> result
    None -> {
      assert attempts > 0 as "Browser submission did not finish"
      process.sleep(50)
      await_turn(turns, attempts - 1)
    }
  }
}

// Use the initial blank tab so the browser never needs a public website.
pub fn browser_submission_writes_a_png_to_the_box_test() {
  case envoy.get("EYG_CHROMIUM") {
    Error(_) -> Nil
    Ok(_) -> {
      let context = helpers.apex_context()
      let send = helpers.dispatch(_, context)
      let owner = member(context.conn)
      let home = box(context, owner, "browser")
      let assert Ok(schema.Terminal(id:, cursor:, ..)) =
        send(client.attach_terminal_operation(owner, home))
        |> client.attach_terminal_response
      let submit = fn(code) {
        send(client.submit_operation(owner, id, cursor, code))
        |> client.submit_response
      }
      let turns = fn(offset) {
        send(client.get_turns_operation(owner, id, offset))
        |> client.get_turns_response
      }
      let status = fn() {
        send(client.get_terminal_operation(owner, id))
        |> client.get_terminal_response
      }

      // A pending browser action leaves the terminal responsive to halt.
      let wait = "perform Browser(WaitFor(Css(\"#missing\")))"
      assert submit(wait) == Ok(Nil)
      assert status() == Ok(schema.TerminalStatus(True, cursor))
      assert turns(0) == Ok([Turn(wait, None)])
      assert submit("1") == Error("409: Terminal is busy")
      assert send(client.halt_terminal_operation(owner, id)).status == 204
      assert turns(0) == Ok([Turn(wait, Some(Error("halted")))])

      // The next submission can use Browser again, even across a Sleep.
      let capture =
        "
        match perform Browser(PageInfo({})) {
          Error(reason) -> { reason }
          Ok(first) -> {
            let _ = perform Sleep(1)
            match perform Browser(Screenshot({})) {
              Error(reason) -> { reason }
              Ok(page) -> {
                match perform WriteFile({path: page.file.name, contents: page.file.content}) {
                  Ok(_) -> { first.url }
                  Error(reason) -> { reason }
                }
              }
            }
          }
        }"
      assert submit(capture) == Ok(Nil)
      assert await_turn(fn() { turns(1) }, 400) == Ok("about:blank")
      assert status() == Ok(schema.TerminalStatus(False, cursor))
      let assert Ok(schema.Revisions([revision])) =
        send(client.box_revisions_operation(owner, home))
        |> client.box_revisions_response
      let root = v1.to_string(revision.root)
      let image =
        operation.get("/roots/" <> root <> "/entries/screenshot.png")
        |> operation.set_header("Authorization", "Bearer " <> owner)
        |> send
      assert image.status == 200
      let assert <<137, 80, 78, 71, 13, 10, 26, 10, _:bits>> = image.body
      Nil
    }
  }
}
