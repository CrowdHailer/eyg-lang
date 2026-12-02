//// Every Railway operation is a GraphQL document posted to the one endpoint.
//// https://docs.railway.com/reference/public-api

import cloud/railway/api/pagination
import cloud/railway/api/schema
import gleam/dynamic/decode
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import oas/generator/utils

pub type Failure {
  GraphqlErrors(List(schema.ApiError))
  RateLimited(retry_after_seconds: Option(Int))
  UnexpectedStatus(response.Response(BitArray))
}

/// The page size for connections fetched page by page.
const page_size = 100

/// Fields of a project, the nested connections are not paginated.
const project_fields =
  "id
  name
  environments { edges { node { id name } } }
  services { edges { node { id name } } }
  volumes { edges { node { id name } } }"

/// The user of an account token, a workspace token has no user.
pub fn me_request(
  base: request.Request(BitArray),
) -> request.Request(BitArray) {
  let document = "query { me { id name email workspaces { id name } } }"
  graphql(base, document, [])
}

pub fn me_response(
  response: response.Response(BitArray),
) -> Result(Result(schema.Identity, Failure), json.DecodeError) {
  decode_response(response, decode.at(["me"], schema.identity_decoder()))
}

/// Projects visible to the token, or only those in a workspace.
pub fn projects_request(
  base: request.Request(BitArray),
  workspace: Option(String),
  after after: Option(String),
) -> request.Request(BitArray) {
  // The workspace argument is only in the document when it is given.
  let #(parameters, arguments, variables) = case workspace {
    None -> #("", "", [])
    Some(workspace) -> #(
      ", $workspaceId: String!",
      ", workspaceId: $workspaceId",
      [
        #("workspaceId", json.string(workspace)),
      ],
    )
  }
  let document =
    "query($first: Int!, $after: String"
    <> parameters
    <> ") { projects(first: $first, after: $after"
    <> arguments
    <> ") { edges { node { "
    <> project_fields
    <> " } } "
    <> pagination.page_info
    <> " } }"
  graphql(base, document, [
    #("first", json.int(page_size)),
    #("after", json.nullable(after, json.string)),
    ..variables
  ])
}

pub fn projects_response(
  response: response.Response(BitArray),
) -> Result(
  Result(pagination.Page(List(schema.Project)), Failure),
  json.DecodeError,
) {
  decode_response(
    response,
    decode.at(["projects"], pagination.decoder(schema.project_decoder())),
  )
}

pub fn project_request(
  base: request.Request(BitArray),
  project: String,
) -> request.Request(BitArray) {
  let document =
    "query($id: String!) { project(id: $id) { " <> project_fields <> " } }"
  graphql(base, document, [#("id", json.string(project))])
}

pub fn project_response(
  response: response.Response(BitArray),
) -> Result(Result(schema.Project, Failure), json.DecodeError) {
  decode_response(response, decode.at(["project"], schema.project_decoder()))
}

/// Deployments of every service and environment in a project, newest first.
pub fn deployments_request(
  base: request.Request(BitArray),
  project: String,
  after after: Option(String),
) -> request.Request(BitArray) {
  let document =
    "query($first: Int!, $after: String, $input: DeploymentListInput!) {
  deployments(first: $first, after: $after, input: $input) {
    edges { node { id status createdAt serviceId environmentId staticUrl } }
    " <> pagination.page_info <> "
  }
}"
  graphql(base, document, [
    #("first", json.int(page_size)),
    #("after", json.nullable(after, json.string)),
    #("input", json.object([#("projectId", json.string(project))])),
  ])
}

pub fn deployments_response(
  response: response.Response(BitArray),
) -> Result(
  Result(pagination.Page(List(schema.Deployment)), Failure),
  json.DecodeError,
) {
  decode_response(
    response,
    decode.at(["deployments"], pagination.decoder(schema.deployment_decoder())),
  )
}

fn graphql(
  base: request.Request(BitArray),
  document: String,
  variables: List(#(String, json.Json)),
) -> request.Request(BitArray) {
  let body =
    json.object([
      #("query", json.string(document)),
      #("variables", json.object(variables)),
    ])
    |> json.to_string
  base
  |> utils.set_method(http.Post)
  |> utils.set_body("application/json; charset=utf-8", <<body:utf8>>)
}

/// GraphQL failures, including authorization, come back as an `errors` list.
/// Validation failures use HTTP 400 with the same envelope.
fn decode_response(
  response: response.Response(BitArray),
  decoder: decode.Decoder(a),
) -> Result(Result(a, Failure), json.DecodeError) {
  case response.status {
    200 | 400 -> {
      let envelope = {
        use errors <- decode.optional_field(
          "errors",
          [],
          decode.list(schema.api_error_decoder()),
        )
        case errors {
          [] -> decode.at(["data"], decode.map(decoder, Ok))
          errors -> decode.success(Error(GraphqlErrors(errors)))
        }
      }
      json.parse_bits(response.body, envelope)
    }
    429 -> {
      let seconds =
        response.get_header(response, "retry-after")
        |> result.try(int.parse)
        |> option.from_result
      Ok(Error(RateLimited(seconds)))
    }
    _ -> Ok(Error(UnexpectedStatus(response)))
  }
}

/// Join the messages of GraphQL errors for display.
pub fn describe(failure: Failure) -> String {
  case failure {
    GraphqlErrors(errors) ->
      errors
      |> list.map(fn(error) { error.message })
      |> string.join("; ")
    RateLimited(Some(seconds)) ->
      "rate limited, retry after " <> int.to_string(seconds) <> " seconds"
    RateLimited(None) -> "rate limited"
    UnexpectedStatus(response) ->
      "unexpected status " <> int.to_string(response.status)
  }
}
