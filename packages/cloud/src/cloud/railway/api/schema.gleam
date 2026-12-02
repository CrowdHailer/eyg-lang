//// Types and decoders for objects in the Railway public GraphQL API.

import gleam/dynamic/decode
import gleam/option.{type Option, None}

pub type Identity {
  Identity(
    id: String,
    name: Option(String),
    email: String,
    workspaces: List(Workspace),
  )
}

pub fn identity_decoder() -> decode.Decoder(Identity) {
  use id <- decode.field("id", decode.string)
  use name <- decode.optional_field(
    "name",
    None,
    decode.optional(decode.string),
  )
  use email <- decode.field("email", decode.string)
  use workspaces <- decode.optional_field(
    "workspaces",
    [],
    decode.list(workspace_decoder()),
  )
  decode.success(Identity(id, name, email, workspaces))
}

pub type Workspace {
  Workspace(id: String, name: String)
}

pub fn workspace_decoder() -> decode.Decoder(Workspace) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  decode.success(Workspace(id, name))
}

/// A project and the resources in it.
pub type Project {
  Project(
    id: String,
    name: String,
    environments: List(Resource),
    services: List(Resource),
    volumes: List(Resource),
  )
}

pub fn project_decoder() -> decode.Decoder(Project) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use environments <- decode.optional_field(
    "environments",
    [],
    connection_decoder(resource_decoder()),
  )
  use services <- decode.optional_field(
    "services",
    [],
    connection_decoder(resource_decoder()),
  )
  use volumes <- decode.optional_field(
    "volumes",
    [],
    connection_decoder(resource_decoder()),
  )
  decode.success(Project(id, name, environments, services, volumes))
}

/// Environments, services and volumes are listed by id and name.
pub type Resource {
  Resource(id: String, name: String)
}

pub fn resource_decoder() -> decode.Decoder(Resource) {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  decode.success(Resource(id, name))
}

pub type Deployment {
  Deployment(
    id: String,
    status: String,
    created_at: String,
    service_id: Option(String),
    environment_id: Option(String),
    static_url: Option(String),
  )
}

pub fn deployment_decoder() -> decode.Decoder(Deployment) {
  use id <- decode.field("id", decode.string)
  use status <- decode.field("status", decode.string)
  use created_at <- decode.field("createdAt", decode.string)
  use service_id <- decode.optional_field(
    "serviceId",
    None,
    decode.optional(decode.string),
  )
  use environment_id <- decode.optional_field(
    "environmentId",
    None,
    decode.optional(decode.string),
  )
  use static_url <- decode.optional_field(
    "staticUrl",
    None,
    decode.optional(decode.string),
  )
  decode.success(Deployment(
    id,
    status,
    created_at,
    service_id,
    environment_id,
    static_url,
  ))
}

/// The nodes of a Relay style connection, `{ edges: [{ node }] }`.
pub fn connection_decoder(node: decode.Decoder(a)) -> decode.Decoder(List(a)) {
  use nodes <- decode.field("edges", decode.list(decode.at(["node"], node)))
  decode.success(nodes)
}

/// GraphQL reports errors in an `errors` list, often with an HTTP 200 status.
pub type ApiError {
  ApiError(message: String)
}

pub fn api_error_decoder() -> decode.Decoder(ApiError) {
  use message <- decode.field("message", decode.string)
  decode.success(ApiError(message))
}
