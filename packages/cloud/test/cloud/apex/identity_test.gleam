import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/helpers
import cloud/identity
import gleam/bit_array
import gleam/json

pub fn sign_up_test() {
  let context = helpers.apex_context()
  let email = helpers.email()
  let password = helpers.password()
  let response =
    client.sign_up_operation(email, password)
    |> helpers.dispatch(context)

  assert 201 == response.status
  let assert Ok(response) = client.sign_in_response(response)
  let response =
    client.me_operation(response.token)
    |> helpers.dispatch(context)

  assert 200 == response.status
  let assert Ok(response) = client.me_response(response)
  assert [] == response.organisations
}

pub fn sign_in_test() {
  let context = helpers.apex_context()
  let email = helpers.email()
  let password = helpers.password()
  let assert Ok(#(user_id, _)) = identity.sign_up(context.conn, email, password)
  let response =
    client.sign_in_operation(email, password)
    |> helpers.dispatch(context)

  assert 200 == response.status
  let assert Ok(body) = bit_array.to_string(response.body)
  let assert Ok(session) = json.parse(body, schema.session_decoder())
  assert user_id == session.user_id
  assert session.token != ""
}

pub fn sign_in_rejects_invalid_credentials_test() {
  let context = helpers.apex_context()
  let email = helpers.email()
  let password = helpers.password()
  let assert Ok(_) = identity.sign_up(context.conn, email, password)
  let wrong_password =
    client.sign_in_operation(email, "an incorrect password")
    |> helpers.dispatch(context)
  let unknown_email =
    client.sign_in_operation(helpers.email(), password)
    |> helpers.dispatch(context)

  assert 401 == wrong_password.status
  assert 401 == unknown_email.status
  assert wrong_password.body == unknown_email.body
}

pub fn sign_out_ends_the_session_test() {
  let context = helpers.apex_context()
  let response =
    client.sign_up_operation(helpers.email(), helpers.password())
    |> helpers.dispatch(context)
  let assert Ok(session) = client.sign_in_response(response)

  let response = helpers.dispatch(client.me_operation(session.token), context)
  let assert Ok(me) = client.me_response(response)
  assert session.user_id == me.user_id

  let response =
    helpers.dispatch(client.sign_out_operation(session.token), context)
  assert 204 == response.status
  let response = helpers.dispatch(client.me_operation(session.token), context)
  assert 401 == response.status
}
