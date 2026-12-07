import cloud/apex/api/schema
import gleam/json
import ogre/operation

pub fn sign_in_operation(email, password) {
  let credentials = schema.EmailAndPassword(email:, password:)
  operation.post("/sign_in")
  |> set_json(schema.email_and_password_to_json(credentials))
}

pub fn sign_up_operation(email, password) {
  let credentials = schema.EmailAndPassword(email:, password:)
  operation.post("/sign_up")
  |> set_json(schema.email_and_password_to_json(credentials))
}

fn set_json(request, data) {
  request
  |> operation.set_header("content-type", "application/json")
  |> operation.set_body(<<json.to_string(data):utf8>>)
}
