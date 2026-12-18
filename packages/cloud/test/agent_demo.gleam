//// Uses the cloud test services and a local scripted Ollama stream.

import cloud/compute
import cloud/compute/agent_session as owner
import cloud/compute/ephemeral
import cloud/compute/streaming
import cloud/helpers
import cloud/overlay
import gleam/erlang/process
import gleam/http
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import ogre/origin
import overlay/chat
import overlay/llm/chat as llm
import overlay/llm/provider
import overlay/llm/provider/ollama
import reki
import touch_grass/policy

pub fn main() {
  helpers.start_db()
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "demo")
  let config =
    ephemeral.Config(context, helpers.hub(), box.id, policy.unrestricted([]))
  let assert Ok(registry) = reki.start(reki.new())
  let local =
    ollama.Config(
      ..ollama.local(),
      origin: origin.Origin(http.Http, "127.0.0.1", Some(31_918)),
    )
  let llm = provider.Llm(provider.Ollama(local), "fixture")
  let model =
    streaming.model(llm, overlay.setup(helpers.hub(), llm).provider_context)
  let assert Ok(handle) =
    owner.open(registry.data, "demo", config, model, fn() { Ok(chat.new()) })
  io.println("One session owner  /  local Ollama fixture  /  real EYG tool")
  assert owner.prompt(handle, "What is 19 + 23?")
  let page = poll(handle, 0, None, False)
  assert owner.Ready == page.status
  io.println(
    "Completed history: "
    <> int.to_string(page.cursor)
    <> " messages, next poll from "
    <> int.to_string(page.cursor),
  )
  owner.close(handle)
}

/// Print each message once and the partial completion as it grows.
/// Queue a follow-up and steering after the first delta.
fn poll(handle, printed, partial: Option(llm.Completion(_)), queued) {
  let page = owner.poll(handle, 0)
  let messages = list.append(page.history, page.run)
  list.drop(messages, printed) |> list.each(fn(message) { describe(message) })
  let partial = case page.partial, partial {
    Some(llm.Completion(content: "", ..)), _ -> partial
    Some(now), Some(before) if now.content == before.content -> partial
    Some(now), _ -> {
      io.println("     partial  " <> string.inspect(now.content))
      Some(now)
    }
    None, _ -> None
  }
  let queued = case queued, partial {
    False, Some(_) -> {
      assert owner.follow_up(handle, "Say goodbye.")
      assert owner.prompt(handle, "Answer briefly.")
      io.println("     queued follow up and steering")
      True
    }
    _, _ -> queued
  }
  case page.status {
    owner.Running -> {
      process.sleep(50)
      poll(handle, list.length(messages), partial, queued)
    }
    _ -> {
      assert queued
      page
    }
  }
}

fn describe(message) {
  case message {
    llm.UserMessage(text:, ..) -> io.println("User       " <> text)
    llm.AssistantMessage(text:, tool_calls: [], ..) ->
      io.println("Assistant  " <> text)
    llm.AssistantMessage(text:, ..) ->
      io.println("Assistant  " <> text <> " [runs EYG]")
    llm.ToolResultMessage(text:, ..) -> io.println("EYG result " <> text)
  }
}
