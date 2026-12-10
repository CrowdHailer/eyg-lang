import bucket
import envoy
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama

pub type Config {
  Config(
    secret_key_base: String,
    bucket: S3Bucket,
    postgres: Postgres,
    hub: origin.Origin,
    port: Int,
    // The llm chats can be with, if there is one.
    llm: Option(provider.Llm),
  )
}

pub type Postgres {
  Postgres(host: String, port: Int, password: String)
}

pub type S3Bucket {
  S3Bucket(credentials: bucket.Credentials, bucket: String)
}

pub fn bucket() -> Result(S3Bucket, Nil) {
  use s3_endpoint <- try(envoy.get("S3_ENDPOINT"))
  use region <- try(envoy.get("S3_REGION"))
  use bucket <- try(envoy.get("S3_BUCKET"))
  use access_key_id <- try(envoy.get("S3_ACCESS_KEY_ID"))
  use secret_access_key <- try(envoy.get("S3_SECRET_ACCESS_KEY"))
  use origin.Origin(scheme:, host:, port:) <- try(origin.from_string_strict(
    s3_endpoint,
  ))
  let credentials =
    bucket.Credentials(
      scheme:,
      port:,
      host:,
      region:,
      access_key_id:,
      secret_access_key:,
      session_token: None,
    )
  S3Bucket(credentials:, bucket:)
  |> Ok
}

pub fn postgres() -> Result(Postgres, Nil) {
  use postgres_host <- try(envoy.get("POSTGRES_HOST"))
  use postgres_port <- try(
    envoy.get("POSTGRES_PORT") |> result.unwrap("5432") |> int.parse,
  )
  use postgres_password <- try(envoy.get("POSTGRES_PASSWORD"))
  Ok(Postgres(
    host: postgres_host,
    port: postgres_port,
    password: postgres_password,
  ))
}

pub fn hub() -> Result(origin.Origin, Nil) {
  envoy.get("EYG_ORIGIN")
  |> result.unwrap("https://eyg.run")
  |> origin.from_string_strict
}

pub fn from_env() {
  use secret_key_base <- try(envoy.get("SECRET_KEY_BASE"))
  use bucket <- try(bucket())
  use postgres <- try(postgres())
  use hub <- try(hub())
  use port <- try(envoy.get("PORT") |> result.unwrap("8080") |> int.parse)
  Ok(Config(secret_key_base:, bucket:, postgres:, hub:, port:, llm: llm()))
}

/// The llm is Ollama's cloud when `OLLAMA_API_KEY` is set, or an Ollama at `OLLAMA_ORIGIN`
/// with the model `OLLAMA_MODEL`. Without either there is no llm.
pub fn llm() -> Option(provider.Llm) {
  case envoy.get("OLLAMA_API_KEY"), envoy.get("OLLAMA_ORIGIN") {
    Ok(token), _ if token != "" ->
      Some(provider.Llm(provider.Ollama(ollama.cloud(token)), "glm-5.3:cloud"))
    _, Ok(at) ->
      case origin.from_string_strict(at) {
        Ok(at) ->
          Some(provider.Llm(
            provider.Ollama(ollama.Config(origin: at, api_key: None)),
            envoy.get("OLLAMA_MODEL") |> result.unwrap("llama3.2"),
          ))
        Error(_) -> None
      }
    _, _ -> None
  }
}
