import cloud/compute/execute
import cloud/config
import cloud/discord/discord
import cloud/schedule
import cloud/schedules
import cloud/session
import cloud/slack/slack
import cloud/storage/blobs
import cloud/trigger
import envoy
import eyg/hub/cache
import gleam/dict
import gleam/erlang/process
import gleam/option.{None, Some}
import gleam/result
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama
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
  let assert Ok(hub) = config.hub()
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
    )
  #(state, llm)
}

pub fn main(bucket) -> Nil {
  let #(state, llm) = setup(bucket)
  let assert Ok(#(schedules, state)) = schedules.load(state)
  let assert Ok(code) = simplifile.read("right_on.eyg")
  let discord_triggers = [#("Right on", code)]
  // TODO keep this execute_state
  let assert Ok(#(discord_triggers, state)) =
    trigger.prepare(discord_triggers, discord.trigger_type(), state)
  let assert Ok(code) = simplifile.read("right_on_slack.eyg")
  let assert Ok(#(slack_triggers, state)) =
    trigger.prepare([#("Right on", code)], slack.trigger_type(), state)
  let assert Ok(sessions) =
    session.start(state.origin, llm, state.secrets, state.blobs)
  let assert Ok(runtime) = schedule.runtime(state)
  let assert Ok(_) = schedule.start(schedules, sessions.data, runtime)
  case dict.get(state.secrets, "SLACK_BOT_TOKEN") {
    Ok(token) -> {
      let assert Ok(_) =
        slack.start_channel(sessions.data, token, slack_triggers)
      Nil
    }
    Error(_) -> Nil
  }
  case dict.get(state.secrets, "DISCORD_BOT_TOKEN") {
    Ok(token) -> {
      let assert Ok(guild) = envoy.get("DISCORD_GUILD_ID")
      let assert Ok(_) =
        discord.start_channel(sessions.data, token, guild, discord_triggers)
      Nil
    }
    Error(_) -> Nil
  }
  process.sleep_forever()
}
