import cloud/railway/api/operations
import cloud/railway/api/pagination
import cloud/railway/api/schema
import gleam/http
import gleam/http/request
import gleam/json
import gleam/list
import gleam/option.{type Option}
import midas/continuation.{type Continuation as K}
import midas/effect

/// Account and workspace tokens are bearer tokens.
/// Create one at https://railway.com/account/tokens
pub fn base_request(token: String) -> request.Request(BitArray) {
  request.new()
  |> request.set_scheme(http.Https)
  |> request.set_host("backboard.railway.com")
  |> request.set_path("/graphql/v2")
  |> request.set_header("authorization", "Bearer " <> token)
  |> request.set_body(<<>>)
}

pub type Context(t) {
  Context(token: String, fetch: effect.Fetch(t))
}

pub type Failure {
  RequestFailed(effect.FetchError)
  InvalidResponse(json.DecodeError)
  ApiFailure(operations.Failure)
}

/// The user and workspaces of an account token.
pub fn me(context: Context(t)) -> K(t, Result(schema.Identity, Failure)) {
  let request = operations.me_request(base_request(context.token))
  use response <- continuation.map(context.fetch(request))
  case response {
    Ok(response) -> handle(operations.me_response(response))
    Error(reason) -> Error(RequestFailed(reason))
  }
}

/// Every project visible to the token, or only those in `workspace`,
/// with their environments, services and volumes.
pub fn projects(
  context: Context(t),
  workspace: Option(String),
) -> K(t, Result(List(schema.Project), Failure)) {
  use pages <- continuation.try_then(
    pagination.fetch_all(projects_page(context, workspace, _)),
  )
  continuation.done(list.flatten(pages))
}

fn projects_page(
  context: Context(t),
  workspace: Option(String),
  after: Option(String),
) -> K(t, Result(pagination.Page(List(schema.Project)), Failure)) {
  let request =
    operations.projects_request(base_request(context.token), workspace, after:)
  use response <- continuation.map(context.fetch(request))
  case response {
    Ok(response) -> handle(operations.projects_response(response))
    Error(reason) -> Error(RequestFailed(reason))
  }
}

/// A project with its environments, services and volumes.
pub fn project(
  context: Context(t),
  project: String,
) -> K(t, Result(schema.Project, Failure)) {
  let request = operations.project_request(base_request(context.token), project)
  use response <- continuation.map(context.fetch(request))
  case response {
    Ok(response) -> handle(operations.project_response(response))
    Error(reason) -> Error(RequestFailed(reason))
  }
}

/// Every deployment in a project, newest first.
pub fn deployments(
  context: Context(t),
  project: String,
) -> K(t, Result(List(schema.Deployment), Failure)) {
  use pages <- continuation.try_then(
    pagination.fetch_all(deployments_page(context, project, _)),
  )
  continuation.done(list.flatten(pages))
}

fn deployments_page(
  context: Context(t),
  project: String,
  after: Option(String),
) -> K(t, Result(pagination.Page(List(schema.Deployment)), Failure)) {
  let request =
    operations.deployments_request(base_request(context.token), project, after:)
  use response <- continuation.map(context.fetch(request))
  case response {
    Ok(response) -> handle(operations.deployments_response(response))
    Error(reason) -> Error(RequestFailed(reason))
  }
}

fn handle(
  decoded: Result(Result(a, operations.Failure), json.DecodeError),
) -> Result(a, Failure) {
  case decoded {
    Ok(Ok(value)) -> Ok(value)
    Ok(Error(reason)) -> Error(ApiFailure(reason))
    Error(reason) -> Error(InvalidResponse(reason))
  }
}
