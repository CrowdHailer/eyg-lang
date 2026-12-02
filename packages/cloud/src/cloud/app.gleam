//// The service: its database, the boxes, terminals and chats, and the server.

import cloud/apex/server
import cloud/assistance/live
import cloud/compute/execute
import cloud/compute/schedule
import cloud/config.{type Config}
import cloud/serial
import cloud/service.{type System, System}
import cloud/storage/blobs
import cloud/storage/db/migrations
import cloud/storage/db/pool
import envoy
import eyg/hub/cache
import gleam/dict
import gleam/erlang/process
import gleam/option.{type Option, None, Some}
import gleam/otp/static_supervisor as supervisor
import gleam/result
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama
import pog
import simplifile

/// Shared runtime configuration for the service and one-shot dev commands.
/// The llm is Ollama's cloud when `OLLAMA_API_KEY` is set, or an Ollama at `OLLAMA_ORIGIN`
/// with the model `OLLAMA_MODEL`. Without either there is no llm.
pub fn setup(bucket) {
  let slack_token = envoy.get("SLACK_BOT_TOKEN")
  let discord_token = envoy.get("DISCORD_BOT_TOKEN")
  let llm = case envoy.get("OLLAMA_API_KEY"), envoy.get("OLLAMA_ORIGIN") {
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
  let assert Ok(hub) =
    envoy.get("EYG_ORIGIN")
    |> result.unwrap("https://eyg.run")
    |> origin.from_string_strict
  let secrets = case discord_token {
    Ok(token) -> dict.from_list([#("DISCORD_BOT_TOKEN", token)])
    Error(_) -> dict.new()
  }
  let secrets = case slack_token {
    Ok(token) -> dict.insert(secrets, "SLACK_BOT_TOKEN", token)
    Error(_) -> secrets
  }
  let secrets = case envoy.get("DISCORD_GUILD_ID") {
    Ok(guild) -> dict.insert(secrets, "DISCORD_GUILD_ID", guild)
    Error(_) -> secrets
  }
  let state =
    execute.State(
      origin: hub,
      cache: cache.ready(),
      secrets:,
      blobs: blobs.new(bucket, "legacy"),
      pins: dict.new(),
    )
  #(state, llm)
}

/// Migrations are applied when the service starts.
/// Chats can be with the configured llm, if there is one, by the name of its model.
pub fn start(
  config: Config,
  state: execute.State,
  llm: Option(provider.Llm),
) -> System {
  let pool_name = process.new_name("db_pool")
  let assert Ok(_) =
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(pool.supervised(pool_name, config.postgres))
    |> supervisor.start
  let conn = pog.named_connection(pool_name)
  let assert Ok(Nil) = migrations.apply_all(conn)
  let assert Ok(policy) = simplifile.read("policy.eyg")
  let assert Ok(boxes) = serial.start()
  let assert Ok(terminals) = serial.start()
  let assert Ok(chats) = serial.start()
  let assert Ok(live) = live.start()
  let system =
    System(
      conn:,
      bucket: config.bucket,
      boxes: boxes.data,
      terminals: terminals.data,
      chats: chats.data,
      origin: state.origin,
      cache: state.cache,
      policy:,
      llms: case llm {
        Some(llm) -> dict.from_list([#(llm.model, llm)])
        None -> dict.new()
      },
      live:,
    )
  let assert Ok(_) =
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(server.supervised(system, config.port))
    |> supervisor.start
  let assert Ok(_) = schedule.start(system)
  system
}
