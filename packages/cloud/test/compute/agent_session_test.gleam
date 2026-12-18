import cloud/compute
import cloud/compute/agent_session as owner
import cloud/compute/ephemeral
import cloud/helpers
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import overlay/agent
import overlay/chat
import overlay/history
import overlay/llm/chat as llm
import pog
import reki
import touch_grass/harness/computer
import touch_grass/policy

fn config(name) {
  let context = helpers.context()
  let assert Ok(box) = compute.create_named_box(context, name)
  ephemeral.Config(
    context,
    helpers.hub(),
    box.id,
    policy.unrestricted(computer.effects()),
  )
}

fn wait(handle, cursor, n) {
  let page = owner.poll(handle, cursor)
  case page.status {
    owner.Running if n > 0 -> {
      process.sleep(10)
      wait(handle, cursor, n - 1)
    }
    _ -> page
  }
}

pub fn session_owner_test() {
  let config = config("home")
  let assert Ok(registry) = reki.start(reki.new())
  let started = process.new_subject()
  let seen = process.new_subject()
  let model = fn(thread, emit) {
    case thread {
      [llm.UserMessage("go", _)] -> {
        emit(llm.Completion("", "stream", []))
        let gate = process.new_subject()
        process.send(started, gate)
        let assert Ok(Nil) = process.receive(gate, 5000)
        Ok(
          llm.Completion("", "streamed", [
            agent.run_code("a", "!int_add(40, 1)"),
            agent.run_code("b", "let _ = perform Sleep(10)\n!int_add(41, 1)"),
          ]),
        )
      }
      _ -> {
        process.send(seen, thread)
        Ok(llm.Completion("", "end", []))
      }
    }
  }
  let open = fn() {
    owner.open(registry.data, "session", config, model, fn() { Ok(chat.new()) })
  }
  let assert Ok(handle) = open()
  assert open() == Ok(handle)
  assert owner.prompt(handle, "go")
  let assert Ok(gate) = process.receive(started, 5000)
  assert owner.follow_up(handle, "later")
  assert owner.prompt(handle, "now")
  let page = owner.poll(handle, owner.start)
  assert owner.Running == page.status
  assert [llm.UserMessage("go", [])] == page.run
  assert Some(llm.Completion("", "stream", [])) == page.partial
  assert ["now"] == page.steering
  assert ["later"] == page.follow_ups

  process.send(gate, Nil)
  let assert Ok([
    _,
    _,
    llm.ToolResultMessage("a", "41", _),
    llm.ToolResultMessage("b", "42", _),
    llm.UserMessage("now", _),
  ]) = process.receive(seen, 5000)
  let assert Ok([_, _, _, _, _, _, llm.UserMessage("later", _)]) =
    process.receive(seen, 5000)
  let done = wait(handle, owner.start, 100)
  assert owner.Ready == done.status
  assert 8 == done.cursor.index
  assert [] == done.run
  assert None == done.partial
  let assert [llm.UserMessage("go", _), ..] = done.history
  assert [] == owner.poll(handle, done.cursor).history
  owner.close(handle)
}

pub fn crashed_model_fails_the_run_test() {
  let config = config("crash")
  let assert Ok(registry) = reki.start(reki.new())
  let model = fn(thread, _emit) {
    case thread {
      [llm.UserMessage("crash", _)] -> panic as "model crashed"
      _ -> Ok(llm.Completion("", "fine", []))
    }
  }
  let assert Ok(handle) =
    owner.open(registry.data, "crash", config, model, fn() { Ok(chat.new()) })
  assert owner.prompt(handle, "crash")
  let page = wait(handle, owner.start, 100)
  let assert owner.Failed(reason) = page.status
  assert reason != ""

  // The session survives and continues.
  assert owner.prompt(handle, "again")
  let page = wait(handle, owner.start, 100)
  assert owner.Ready == page.status
  assert [llm.UserMessage("again", []), llm.AssistantMessage("", "fine", [])]
    == page.history
  owner.close(handle)
}

pub fn abort_running_tool_test() {
  let config = config("abort")
  let assert Ok(registry) = reki.start(reki.new())
  let model = fn(thread, _emit) {
    case thread {
      [llm.UserMessage("wait", _)] ->
        Ok(
          llm.Completion("", "", [
            agent.run_code("slow", "perform Sleep(60000)"),
          ]),
        )
      _ -> Ok(llm.Completion("", "done", []))
    }
  }
  let assert Ok(handle) =
    owner.open(registry.data, "abort", config, model, fn() { Ok(chat.new()) })
  assert !owner.abort(handle)
  assert owner.prompt(handle, "wait")
  let _ = wait_for_run(handle, 100)
  assert owner.abort(handle)
  let page = owner.poll(handle, owner.start)
  assert owner.Ready == page.status
  let assert [
    llm.UserMessage("wait", []),
    llm.AssistantMessage(..),
    llm.ToolResultMessage("slow", "Interrupted; outcome unknown", []),
  ] = page.history
  owner.close(handle)
}

/// Wait until the model has asked for a tool call.
fn wait_for_run(handle, n) {
  let page = owner.poll(handle, owner.start)
  case page.run {
    [_, _] -> page
    _ if n > 0 -> {
      process.sleep(10)
      wait_for_run(handle, n - 1)
    }
    _ -> panic as "no tool call"
  }
}

pub fn restart_from_postgres_test() {
  let config = config("restart")
  let seen = process.new_subject()
  let model = fn(thread, _emit) {
    process.send(seen, thread)
    Ok(llm.Completion("", "noted", []))
  }
  let assert Ok(registry) = reki.start(reki.new())
  let assert Ok(first) =
    owner.open(registry.data, "restart", config, model, fn() { Ok(chat.new()) })
  assert owner.prompt(first, "remember 42")
  let page = wait(first, owner.start, 100)
  owner.close(first)

  // A writer stores each completed message, the row key is its index.
  let payload =
    json.array(page.history, history.encode)
    |> json.to_string
  let context = helpers.context()
  let assert Ok(rows) =
    pog.transaction(context.conn, fn(conn) {
      use _ <- result.try(
        pog.query(
          "CREATE TEMP TABLE agent_messages (index bigint PRIMARY KEY, body jsonb NOT NULL) ON COMMIT DROP",
        )
        |> pog.execute(conn),
      )
      use _ <- result.try(
        pog.query(
          "INSERT INTO agent_messages SELECT i - 1, e FROM jsonb_array_elements($1::text::jsonb) WITH ORDINALITY AS t(e, i)",
        )
        |> pog.parameter(pog.text(payload))
        |> pog.execute(conn),
      )
      use returned <- result.map(
        pog.query("SELECT body::text FROM agent_messages ORDER BY index")
        |> pog.returning(decode.field(0, decode.string, decode.success))
        |> pog.execute(conn),
      )
      returned.rows
    })
  let load = fn() {
    list.try_map(rows, json.parse(_, history.decoder()))
    |> result.map(fn(messages) { chat.Chat(list.reverse(messages), chat.Ready) })
    |> result.replace_error("bad history")
  }

  let assert Ok(registry) = reki.start(reki.new())
  let assert Ok(second) =
    owner.open(registry.data, "restart", config, model, load)
  // A reader from before the restart is told to start again.
  let restored = owner.poll(second, page.cursor)
  assert restored.replace
  assert page.history == restored.history
  assert [] == owner.poll(second, restored.cursor).history
  assert !owner.poll(second, restored.cursor).replace
  assert owner.prompt(second, "what number?")
  let assert Ok(_) = process.receive(seen, 1000)
  let assert Ok([
    llm.UserMessage("remember 42", []),
    llm.AssistantMessage("", "noted", []),
    llm.UserMessage("what number?", []),
  ]) = process.receive(seen, 1000)
  assert owner.Ready == wait(second, restored.cursor, 100).status
  owner.close(second)
}
