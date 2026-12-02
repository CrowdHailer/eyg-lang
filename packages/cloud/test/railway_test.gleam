import cloud/railway/api/client
import cloud/railway/api/operations
import cloud/railway/api/schema
import gleam/bit_array
import gleam/dynamic/decode
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import midas/continuation
import midas/effect

fn reply(status, body: String) {
  continuation.return(Ok(
    response.new(status) |> response.set_body(bit_array.from_string(body)),
  ))
}

fn variables(req: request.Request(BitArray)) {
  let decoder = {
    use query <- decode.field("query", decode.string)
    use after <- decode.then(decode.optionally_at(
      ["variables", "after"],
      None,
      decode.optional(decode.string),
    ))
    decode.success(#(query, after))
  }
  let assert Ok(body) = json.parse_bits(req.body, decoder)
  body
}

pub fn me_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(req) {
      req.method |> should.equal(http.Post)
      req.host |> should.equal("backboard.railway.com")
      req.path |> should.equal("/graphql/v2")
      request.get_header(req, "authorization")
      |> should.equal(Ok("Bearer test-token"))
      request.get_header(req, "content-type")
      |> should.equal(Ok("application/json; charset=utf-8"))
      let #(query, _) = variables(req)
      string.contains(query, "me {") |> should.be_true
      reply(
        200,
        "{\"data\":{\"me\":{\"id\":\"u1\",\"name\":\"Ada\",\"email\":\"ada@example.com\",\"workspaces\":[{\"id\":\"w1\",\"name\":\"Ada's Projects\"}]}}}",
      )
    })
  client.me(context)(fn(x) { x })
  |> should.equal(
    Ok(
      schema.Identity("u1", Some("Ada"), "ada@example.com", [
        schema.Workspace("w1", "Ada's Projects"),
      ]),
    ),
  )
}

pub fn graphql_errors_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(_) {
      reply(
        200,
        "{\"data\":null,\"errors\":[{\"message\":\"Not Authorized\",\"extensions\":{}}]}",
      )
    })
  client.me(context)(fn(x) { x })
  |> should.equal(
    Error(
      client.ApiFailure(
        operations.GraphqlErrors([schema.ApiError("Not Authorized")]),
      ),
    ),
  )
}

pub fn invalid_query_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(_) {
      reply(
        400,
        "{\"errors\":[{\"message\":\"Cannot query field \\\"x\\\" on type \\\"Query\\\".\"}]}",
      )
    })
  let assert Error(client.ApiFailure(operations.GraphqlErrors([_]))) =
    client.project(context, "p1")(fn(x) { x })
}

pub fn rate_limited_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(_) {
      continuation.return(Ok(
        response.new(429)
        |> response.set_header("retry-after", "30")
        |> response.set_body(<<>>),
      ))
    })
  client.me(context)(fn(x) { x })
  |> should.equal(Error(client.ApiFailure(operations.RateLimited(Some(30)))))
}

pub fn missing_field_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(_) {
      reply(200, "{\"data\":{\"me\":{\"id\":\"u1\"}}}")
    })
  let assert Error(client.InvalidResponse(_)) = client.me(context)(fn(x) { x })
}

pub fn network_failure_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(_) {
      continuation.return(Error(effect.NetworkError("unavailable")))
    })
  client.me(context)(fn(x) { x })
  |> should.equal(
    Error(client.RequestFailed(effect.NetworkError("unavailable"))),
  )
}

const project_one =
  "{\"id\":\"p1\",\"name\":\"eyg\",
  \"environments\":{\"edges\":[{\"node\":{\"id\":\"e1\",\"name\":\"production\"}}]},
  \"services\":{\"edges\":[{\"node\":{\"id\":\"s1\",\"name\":\"cloud\"}},{\"node\":{\"id\":\"s2\",\"name\":\"Postgres\"}}]},
  \"volumes\":{\"edges\":[{\"node\":{\"id\":\"v1\",\"name\":\"postgres-volume\"}}]}}"

const project_two =
  "{\"id\":\"p2\",\"name\":\"empty\",
  \"environments\":{\"edges\":[]},
  \"services\":{\"edges\":[]},
  \"volumes\":{\"edges\":[]}}"

pub fn projects_pages_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(req) {
      let #(query, after) = variables(req)
      // Without a workspace the document does not use the argument.
      string.contains(query, "workspaceId") |> should.be_false
      case after {
        None ->
          reply(
            200,
            "{\"data\":{\"projects\":{\"edges\":[{\"node\":"
              <> project_one
              <> "}],\"pageInfo\":{\"hasNextPage\":true,\"endCursor\":\"c1\"}}}}",
          )
        Some("c1") ->
          reply(
            200,
            "{\"data\":{\"projects\":{\"edges\":[{\"node\":"
              <> project_two
              <> "}],\"pageInfo\":{\"hasNextPage\":false,\"endCursor\":\"c2\"}}}}",
          )
        Some(_) -> panic as "unexpected cursor"
      }
    })
  client.projects(context, None)(fn(x) { x })
  |> should.equal(
    Ok([
      schema.Project(
        "p1",
        "eyg",
        [schema.Resource("e1", "production")],
        [schema.Resource("s1", "cloud"), schema.Resource("s2", "Postgres")],
        [schema.Resource("v1", "postgres-volume")],
      ),
      schema.Project("p2", "empty", [], [], []),
    ]),
  )
}

pub fn workspace_projects_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(req) {
      let decoder = decode.at(["variables", "workspaceId"], decode.string)
      json.parse_bits(req.body, decoder) |> should.equal(Ok("w1"))
      reply(
        200,
        "{\"data\":{\"projects\":{\"edges\":[],\"pageInfo\":{\"hasNextPage\":false,\"endCursor\":null}}}}",
      )
    })
  client.projects(context, Some("w1"))(fn(x) { x })
  |> should.equal(Ok([]))
}

pub fn project_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(req) {
      json.parse_bits(req.body, decode.at(["variables", "id"], decode.string))
      |> should.equal(Ok("p2"))
      reply(200, "{\"data\":{\"project\":" <> project_two <> "}}")
    })
  client.project(context, "p2")(fn(x) { x })
  |> should.equal(Ok(schema.Project("p2", "empty", [], [], [])))
}

pub fn deployments_test() {
  let context =
    client.Context(token: "test-token", fetch: fn(req) {
      json.parse_bits(
        req.body,
        decode.at(["variables", "input", "projectId"], decode.string),
      )
      |> should.equal(Ok("p1"))
      reply(
        200,
        "{\"data\":{\"deployments\":{\"edges\":[{\"node\":{\"id\":\"d1\",\"status\":\"SUCCESS\",\"createdAt\":\"2026-12-01T10:00:00.000Z\",\"serviceId\":\"s1\",\"environmentId\":\"e1\",\"staticUrl\":\"cloud.up.railway.app\"}},{\"node\":{\"id\":\"d0\",\"status\":\"REMOVED\",\"createdAt\":\"2026-11-30T10:00:00.000Z\",\"serviceId\":\"s1\",\"environmentId\":\"e1\",\"staticUrl\":null}}],\"pageInfo\":{\"hasNextPage\":false,\"endCursor\":\"c\"}}}}",
      )
    })
  client.deployments(context, "p1")(fn(x) { x })
  |> should.equal(
    Ok([
      schema.Deployment(
        "d1",
        "SUCCESS",
        "2026-12-01T10:00:00.000Z",
        Some("s1"),
        Some("e1"),
        Some("cloud.up.railway.app"),
      ),
      schema.Deployment(
        "d0",
        "REMOVED",
        "2026-11-30T10:00:00.000Z",
        Some("s1"),
        Some("e1"),
        None,
      ),
    ]),
  )
}
