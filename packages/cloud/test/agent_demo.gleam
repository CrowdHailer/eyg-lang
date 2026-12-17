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
import gleam/option.{Some}
import gleam/string
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/session as s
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
    owner.open(registry.data, "demo", config, model, fn() { Ok(s.new()) })
  io.println("One session owner  /  local Ollama fixture  /  real EYG tool")
  assert owner.prompt(handle, "What is 19 + 23?")
  poll(handle, s.beginning, False)
  let log = owner.poll(handle, s.beginning, False)
  let assert Ok(s.Persistent(s.Entry(_, _, s.RunEnded(s.Finished)))) =
    list.last(log.items)
  assert list.all(log.items, fn(item) {
    case item {
      s.Persistent(_) -> True
      s.Delta(..) -> False
    }
  })
  io.println(
    "Persistent poll: "
    <> int.to_string(list.length(log.items))
    <> " events, no chunks",
  )
  owner.close(handle)
}

fn poll(handle, cursor, queued) {
  let page = owner.poll(handle, cursor, True)
  let queued =
    list.fold(page.items, queued, fn(queued, item) {
      case item {
        s.Delta(_, chunk) -> {
          case chunk.tool_calls {
            [] -> io.println("     delta  " <> string.inspect(chunk.content))
            _ -> io.println("     delta  tool call")
          }
          case queued {
            False -> {
              assert owner.enqueue(handle, s.FollowUp, "Say goodbye.")
              assert owner.enqueue(handle, s.Steering, "Answer briefly.")
              True
            }
            True -> True
          }
        }
        s.Persistent(entry) -> {
          let line = case entry.event {
            s.GenerationFinished(c) -> "Assistant  " <> c.content
            s.ToolFinished(_, result) -> "EYG result  " <> result.text
            s.ToolStarted(_) -> "Tool  run"
            event -> string.inspect(event)
          }
          io.println(int.to_string(entry.sequence) <> "   " <> line)
          queued
        }
      }
    })
  case page.state {
    s.Idle -> {
      assert queued
    }
    s.Running(_) -> {
      process.sleep(50)
      poll(handle, page.cursor, queued)
    }
  }
}
