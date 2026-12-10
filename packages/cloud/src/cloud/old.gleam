//// Slack, Discord and the scheduled check-in, started beside the service.

import cloud/assistance
import cloud/assistance/channels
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
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import pog
import simplifile

/// Shared runtime configuration for the service and one-shot dev commands.
/// The llm is Ollama's cloud when `OLLAMA_API_KEY` is set, or an Ollama at `OLLAMA_ORIGIN`
/// with the model `OLLAMA_MODEL`. Without either there is no llm.
pub fn setup(bucket) {
  let slack_token = envoy.get("SLACK_BOT_TOKEN")
  let discord_token = envoy.get("DISCORD_BOT_TOKEN")
  let llm = config.llm()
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

/// Start Slack, Discord and the scheduled check-in beside the service, `in` is Assistance in an organisation.
pub fn start(
  conn: pog.Connection,
  in: fn(String) -> assistance.Context,
  bucket,
) -> Nil {
  let #(state, llm) = setup(bucket)
  // The check-in to the #noise channel is a demo, it only runs when asked for.
  let #(schedules, state) = case envoy.get("DISCORD_NOISE") {
    Error(Nil) -> #([], state)
    Ok(_) ->
      case schedules.load(state) {
        Ok(loaded) -> loaded
        Error(reason) -> {
          io.println_error(reason)
          #([], state)
        }
      }
  }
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
  // Discord channels are chats and terminals in a box that is chosen explicitly.
  case
    dict.get(state.secrets, "DISCORD_BOT_TOKEN"),
    envoy.get("DISCORD_BOX"),
    llm
  {
    Ok(token), Ok(box), Some(llm) -> {
      let assert Ok(guild) = envoy.get("DISCORD_GUILD_ID")
      let assert Ok(channels) = channels.new(conn, in, box, llm.model)
      let selected =
        envoy.get("DISCORD_CHANNELS")
        |> result.map(fn(names) {
          string.split(names, ",") |> list.map(string.trim)
        })
        |> option.from_result
      let assert Ok(_) =
        discord.start_channel(
          sessions.data,
          channels,
          token,
          guild,
          selected,
          discord_triggers,
        )
      Nil
    }
    Ok(_), Error(Nil), _ ->
      io.println_error(
        "Discord needs DISCORD_BOX, the id of the box its channels chat in",
      )
    Ok(_), _, None ->
      io.println_error("Discord needs an llm to chat with, see OLLAMA_API_KEY")
    Error(_), _, _ -> Nil
  }
}
