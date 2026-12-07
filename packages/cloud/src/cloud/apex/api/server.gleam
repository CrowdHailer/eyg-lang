import gleam/http/response
import gleam/json
import howdy/content

pub fn json(
  body: json.Json,
  status: Int,
) -> response.Response(content.Content) {
  response.new(status)
  |> response.set_header("content-type", "application/json; charset=utf-8")
  |> response.set_body(content.Text(json.to_string(body)))
}

pub fn reason(
  status: Int,
  reason: String,
) -> response.Response(content.Content) {
  json(json.object([#("reason", json.string(reason))]), status)
}

pub fn unauthorized() {
  reason(401, "The email, password or token is not valid")
}
