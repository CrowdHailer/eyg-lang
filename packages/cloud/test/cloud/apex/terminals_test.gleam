import cloud/access
import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/helpers
import cloud/identity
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
}
