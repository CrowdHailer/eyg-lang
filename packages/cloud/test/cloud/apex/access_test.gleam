import cloud/apex/api/client
import cloud/helpers

pub fn sign_up_test() {
  let context = helpers.apex_context()
  let email = helpers.email()
  let password = helpers.password()
  let response =
    client.sign_up_operation(email, password)
    |> helpers.dispatch(context)

  assert 201 == response.status
}
