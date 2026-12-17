import cloud/compute
import cloud/compute/agent_session as owner
import cloud/compute/ephemeral
import cloud/helpers
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/result
import oas/generator/utils
import overlay/langfuse
import overlay/llm/chat
import overlay/llm/tool
import overlay/session as s
import pog
import reki
import touch_grass/harness/computer
import touch_grass/policy

fn run(id, code) {
  let args = dict.from_list([#("code", utils.String(code))])
  tool.Call(id, tool.FunctionCall("run", args))
}

pub fn session_owner_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "home")
  let config =
    ephemeral.Config(
      context,
      helpers.hub(),
      box.id,
      policy.unrestricted(computer.effects()),
    )
  let assert Ok(registry) = reki.start(reki.new())
  let started = process.new_subject()
  let release = process.new_subject()
  let model = fn(history, emit) {
    case history {
      [chat.UserMessage("go", _)] -> {
        emit(chat.Completion("", "streaming", []))
        let gate = process.new_subject()
        process.send(started, gate)
        let assert Ok(Nil) = process.receive(gate, 5000)
        Ok(
          chat.Completion("", "done", [
            run("a", "let x = 41"),
            run("b", "let _ = perform Sleep(10)\n!int_add(x, 1)"),
          ]),
        )
      }
      _ -> {
        process.send(release, history)
        Ok(chat.Completion("", "end", []))
      }
    }
  }
  let open = fn() {
    owner.open(registry.data, "session", config, model, fn() { Ok(s.new()) })
  }
  let assert Ok(handle) = open()
  assert open() == Ok(handle)
  assert owner.prompt(handle, "go")
  let assert Ok(gate) = process.receive(started, 5000)
  assert !owner.prompt(handle, "busy")
  assert owner.enqueue(handle, s.FollowUp, "later")
  assert owner.enqueue(handle, s.Steering, "now")
  let page = owner.poll(handle, s.beginning, True)
  let assert [_, _, s.Delta(..), _, _] = page.items
  assert list.length(owner.poll(handle, s.beginning, False).items) == 4
  process.send(gate, Nil)
  let assert Ok([
    _,
    _,
    _,
    chat.ToolResultMessage("b", "42", _),
    chat.UserMessage("now", _),
  ]) = process.receive(release, 5000)
  let assert Ok([_, _, _, _, _, _, chat.UserMessage("later", _)]) =
    process.receive(release, 5000)
  let done = wait(handle, page.cursor, 100)
  assert done.state == s.Idle
  assert owner.poll(handle, done.cursor, True).items == []
  owner.close(handle)
}

fn wait(handle, cursor, n) {
  let page = owner.poll(handle, cursor, True)
  case page.state {
    s.Running(_) if n > 0 -> {
      process.sleep(10)
      wait(handle, cursor, n - 1)
    }
    _ -> page
  }
}

pub fn restart_from_postgres_test() {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, "restart")
  let config =
    ephemeral.Config(
      context,
      helpers.hub(),
      box.id,
      policy.unrestricted(computer.effects()),
    )
  let assert Ok(registry) = reki.start(reki.new())
  let assert #(a, Some(s.Fetch(id))) = s.update(s.new(), s.Prompt("first"), 1)
  let #(a, _) =
    s.update(a, s.Chunk(id, chat.Completion("", "uncommitted", [])), 2)
  let #(tail, _) = s.poll(a, s.beginning, True)
  let payloads =
    s.entries(a, 0) |> json.array(langfuse.event("trace", _)) |> json.to_string
  let assert Ok(rows) =
    pog.transaction(context.conn, fn(conn) {
      use _ <- result.try(
        pog.query(
          "CREATE TEMP TABLE agent_events (seq bigint PRIMARY KEY, body jsonb NOT NULL) ON COMMIT DROP",
        )
        |> pog.execute(conn),
      )
      use _ <- result.try(
        pog.query(
          "INSERT INTO agent_events SELECT (e->'metadata'->>'sequence')::bigint, e FROM jsonb_array_elements($1::text::jsonb) AS e",
        )
        |> pog.parameter(pog.text(payloads))
        |> pog.execute(conn),
      )
      use returned <- result.map(
        pog.query("SELECT body::text FROM agent_events ORDER BY seq")
        |> pog.returning(decode.field(0, decode.string, decode.success))
        |> pog.execute(conn),
      )
      returned.rows
    })
  let seen = process.new_subject()
  let model = fn(history, _) {
    process.send(seen, history)
    Ok(chat.Completion("", "recovered", []))
  }
  let assert Ok(handle) =
    owner.open(registry.data, "restart", config, model, fn() {
      langfuse.restore(rows, 3) |> result.replace_error("bad journal")
    })
  let page = owner.poll(handle, tail, True)
  assert page.state == s.Idle
  let assert [_, _, s.Persistent(s.Entry(_, _, s.RunEnded(s.Interrupted)))] =
    page.items
  assert owner.prompt(handle, "next")
  let assert Ok([chat.UserMessage("first", []), chat.UserMessage("next", [])]) =
    process.receive(seen, 1000)
  assert wait(handle, page.cursor, 100).state == s.Idle
  owner.close(handle)
}
