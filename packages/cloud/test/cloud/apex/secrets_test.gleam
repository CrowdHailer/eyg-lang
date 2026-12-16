import cloud/apex/api/client
import cloud/helpers

pub fn organisation_secrets_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let set = fn(name, value) {
    client.set_secret_operation(token, name, value)
    |> helpers.dispatch(context)
  }
  let names = fn() {
    let assert Ok(secrets) =
      client.list_secrets_operation(token)
      |> helpers.dispatch(context)
      |> client.list_secrets_response
    secrets.names
  }
  assert 204 == set("TOKEN", "abc").status
  assert 204 == set("A_KEY", "def").status
  assert 422 == set("lower", "x").status
  // Only names are listed.
  assert ["A_KEY", "TOKEN"] == names()

  let response =
    client.delete_secret_operation(token, "TOKEN")
    |> helpers.dispatch(context)
  assert 204 == response.status
  assert ["A_KEY"] == names()
}
