# Sessions and agent hosts

Start with [overlay/session](src/overlay/session.gleam). It is a pure reducer shared by the JavaScript and Erlang targets. The host owns the latest session value. Pass it a message and a Unix timestamp in milliseconds. Keep the returned session and perform the optional action exactly once.

## Build a tiny CLI

Use Gleam and Bun. From the repository root run

```sh
cd packages/overlay
gleam deps download
```

Create `test/tiny.gleam` with the following contents, or use the [checked-in version](test/tiny.gleam). The test directory makes the development dependency `argv` available. No API key, database or network is needed after dependency installation.

```gleam
import argv
import gleam/io
import gleam/option.{None, Some}
import gleam/string
import overlay/langfuse
import overlay/llm/chat
import overlay/session as agent

pub fn main() {
  let prompt = string.join(argv.load().arguments, " ")
  let assert #(session, Some(agent.Fetch(id))) =
    agent.update(agent.new(), agent.Prompt(prompt), langfuse.now())

  // An offline model that echoes the user.
  let assert [chat.UserMessage(text, _)] = agent.history(session)
  let reply = chat.Completion("", "Echo: " <> text, [])
  let assert #(session, None) =
    agent.update(session, agent.Completed(id, Ok(reply)), langfuse.now())

  let assert [_, answer] = agent.history(session)
  io.println(chat.text(answer))
}
```

Run it from the same directory.

```sh
gleam run --target javascript --runtime bun -m tiny -- hello Overlay
```

Expect `Echo: hello Overlay`. The assertions describe this deliberately limited one-response model. To use a provider, send it `agent.history(session)` in chronological order. Pass its result back with the fetch ID. Handle `Some(Execute(key, call))` by running the tool under your host's policy and sending `Returned(key, result)`. Repeat until the session is idle. The [real CLI](../gleam_cli/src/eyg/cli/overlay.gleam) does this in `inner_loop`.

## What belongs where

| Concept | Lifetime and contents |
| --- | --- |
| Session | A conversation across prompts. The opaque value holds current state, two input queues, a journal and the active generation's stream. |
| Run | A prompt accepted while idle starts a run. It can span multiple turns and accept additional messages. |
| Turn | One generation followed by its requested tool calls in order. A new provider request starts a new turn. |
| Phase | Either generating with a partial completion, or executing with a current call, request key and remaining calls. |
| Message | Input to the reducer, including replies from the host. |
| Action | Work the host must perform. A queue update and a stream chunk return no action while the existing request continues. |
| Event | A committed fact. Only the top-level journal retains previous turns. History is a projection of the journal. |

Run, turn and execution keys are start-event sequence numbers within the session. A provider can reuse or omit tool IDs. Use the reducer's key when returning results. It discards late replies. Serialize updates for each session.

### Steering, follow-up and abort

- Send `Prompt(text)` when idle. While running use `Enqueue(Steering, text)` or `Enqueue(FollowUp, text)`.
- At each turn boundary, finish the entire batch and take one steering message, oldest first. If the model requested tools, fetch again even without steering.
- When the model would otherwise stop, take one follow-up. It stays in the same run. Queued text enters model history only on delivery.
- Abort closes outstanding tool IDs as interrupted. Failure, abort and recovery end the run and clear pending input. Undelivered text remains in the journal. Cancellation cannot undo a side effect already performed.
- Hosts can display queued text with `pending`, the phase with `state`, and completed messages with `history`. The use of `None` for an action does not imply idle.

### Polling

Start with `session.beginning`. Each reader keeps its own cursor. Call `session.poll(agent, cursor, streaming)` and replace the cursor with the first element of the returned pair. The second element contains items in order, strictly after the supplied position. Reading never consumes another reader's items.

A cursor pairs the durable sequence with a chunk offset. Each commit increments the sequence and resets the offset. A chunk increments only the offset. A steering event can therefore occur between chunks. A non-streaming poll returns only persistent entries and advances past filtered chunks. Use a separate cursor for each subscription. For a database writer, use `entries(agent, last_committed_sequence)`.

The final completion **replaces** the partial text in a view. Once it arrives the active stream is discarded. A slow reader receives the full completion and may never see its deltas. A crash can lose the entire transient tail without hiding the next durable entry. The journal grows with session length. Close unused actors and discard finished sessions when appropriate.

## Cloud

[agent_session](../cloud/src/cloud/compute/agent_session.gleam) is an opt-in cloud host. It leaves the older channel and trigger service intact. Start a single `reki` registry at application startup. Authorize the organisation and box before opening a session. The first open fixes the configuration for that owner.

```gleam
let assert Ok(registry) = reki.start(reki.new())
let config = ephemeral.Config(context, hub, box_id, policy)
let model = streaming.model(llm, overlay.setup(hub, llm).provider_context)
let assert Ok(owner) =
  agent_session.open(registry.data, session_id, config, model, fn() {
    Ok(session.new())
  })
let accepted = agent_session.prompt(owner, "What is 19 + 23?")
let page = agent_session.poll(owner, session.beginning, True)
```

Use `page.cursor` on subsequent polls. Each page includes a current state snapshot and both queues. The streaming flag filters the item list. The owner accepts `enqueue`, `abort` and `close`. The registry key is the organisation, box and session ID. It is local to one BEAM instance. The owner starts short-lived I/O workers so its mailbox remains responsive. It never starts a separate terminal actor.

[ephemeral](../cloud/src/cloud/compute/ephemeral.gleam) returns a pending action, a rejection or a completed scope and result. Both hosts interpret `do_action` and route immediate replies or deferred receipts back through `update`. The previous scope survives a failed evaluation. Only the standalone host manages terminal history, waiters and idle timers.

### Run the streamed demo

Follow [Cloud local setup](../cloud/CONTRIBUTING.md) to start Postgres and S3 and run migrations. In one shell from `packages/cloud`, run `bun examples/ollama.mjs`. In another from that directory run

```sh
(set -a; source .env.local; set +a; gleam run -m agent_demo)
```

The local HTTP fixture scripts Ollama responses. The session executes real EYG arithmetic in a fresh test box with no host effects enabled. The demo enqueues a follow-up before steering. Look for the result 42, steering delivery, the answer, follow-up delivery and a final persistent poll. Stop the fixture with Ctrl+C.

## Langfuse and crash recovery

`langfuse.event(trace_id, entry)` is total over durable entries. It produces a Langfuse `event-create` body. Supply a stable trace ID per run and wrap the body in your transport's ingestion envelope. Streaming deltas have a different type and cannot be passed to the encoder. This code does not transmit data. Bodies can contain prompts, thinking, tool arguments, images and results. Protect local rows and redact a separate export copy before sending telemetry.

A future writer can store these bodies in JSONB with a unique key over organisation, box, session and sequence. Insert all rows from an update atomically and advance the writer's checkpoint only after commit. For stronger durability, commit before dispatching an action. A polling job alone can lose work between polls. If durable history rolls back behind a client cursor, reconnect from the beginning.

Read the original rows in ascending sequence order, cast JSONB to text and call `langfuse.restore(rows, now_ms)` inside the lazy loader. Replay validates each complete transition including derived rows, rejects gaps and partial transitions, and ignores returned actions. Version 1 requires these transition rules. Keep that decoder or migrate rows if the rules change. A previously active run gains interruption records and becomes idle. Persist those new records on the next write. The [Postgres integration test](../cloud/test/compute/agent_session_test.gleam) uses a temporary table and a fresh owner.

This restores conversational state. It cannot restore an HTTP connection, a pending continuation or the terminal's in-memory variable bindings. The box filesystem is separate and survives. Persist a scope checkpoint separately if a future host needs bindings across restarts. Never rerun old tool code to reconstruct scope.

## Browser, CLI and AG-UI

The [web component](../overlay_web/src/overlay/web/state.gleam) owns the draft, provider settings, browser reader, undecoded bytes and effect handles. While busy, Enter steers and Alt+Enter queues a follow-up. The [CLI](../gleam_cli/src/eyg/cli/overlay.gleam) owns ANSI styling and execution context. It reads the next prompt when idle.

For a local AG-UI server run these commands from `packages/overlay`.

```sh
gleam build --target javascript
bun examples/ag_ui.mjs
```

In another shell send

```sh
curl -N http://127.0.0.1:3030/ -H 'Content-Type: application/json' \
  -d '{"threadId":"demo","runId":"one","state":{},"messages":[{"id":"u1","role":"user","content":"hello"}],"tools":[],"context":[],"forwardedProps":{}}'
```

The [adapter](src/overlay/ag_ui.gleam) accepts a final text user message, emits run, tool and assistant text events, and returns the updated session. The demo keeps sessions by thread ID, uses an offline echo tool, and sends one content event per completed reply. It is a local subset with no authentication, client-side tools, state synchronization or thread eviction. Use a fresh run ID for each request.
