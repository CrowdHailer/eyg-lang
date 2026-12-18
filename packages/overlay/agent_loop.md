# The agent loop

[overlay/chat](src/overlay/chat.gleam) and [overlay/agent](src/overlay/agent.gleam) are a side effect free agent loop shared by the JavaScript and Erlang targets.
A host keeps the latest `Chat`, performs the actions it returns and passes each reply back.
Hosts own time, streaming, model configuration and code execution.

## Concepts

| Concept | Contents |
| --- | --- |
| Chat | The completed history, in reverse order, and a status: `Ready`, `Running` with queued follow-ups, or `Failed` with the run that failed. |
| Run | Started by a prompt while ready. It holds the messages of completed turns, the current turn and queued steering. |
| Turn | One completion and the tool calls it requests. A turn has a prompt when it starts the run or delivers steering, and none when it only returns tool results. |
| Action | `CompleteAfter(ref, thread)` asks for a completion of the chronological thread. `ExecuteCode(ref, source)` asks for EYG source to be evaluated. |

The chat history is append only.
A reference is the index a reply will take in that history, so it is unique in a chat.
Pass it back with `from_llm` or `from_evaluation`.
Replies that do not match the current turn, including those requested before an abort, are ignored.
Provider tool call ids are kept for the provider and never used as references.

## Messages

- `prompt` starts a run when ready, or steers a running one. Steering is delivered at the end of the current turn, after the whole tool batch has finished.
- `follow_up` waits until the agent would otherwise stop, then starts a new run. When ready it is sent at once.
- All the tool calls of a completion are requested together. Run them in parallel or in order, results are returned to the model in call order. Invalid calls are answered without being executed. Long results are truncated with a marker.
- A failed completion leaves the chat `Failed`. `retry` requests the same completion again, while `prompt` continues from the turns that completed.
- `abort` keeps the current prompt and any response with tool calls. Unfinished calls are recorded as interrupted, undelivered steering and follow-ups are dropped.

## Build a tiny CLI

From `packages/overlay` run

```sh
gleam run --target javascript --runtime bun -m tiny -- hello Overlay
```

Expect `Echo: hello Overlay`.
[test/tiny.gleam](test/tiny.gleam) prompts a chat, then performs actions until there are none.
Its offline model runs the prompt as code and its executor echoes the source.
To use a provider send it the thread from `CompleteAfter`.
To evaluate code run the source under your host's policy.

## Hosts

The [CLI](../gleam_cli/src/eyg/cli/overlay.gleam) performs actions in order in `inner_loop`, owns ANSI styling and reports a failed run before reading the next prompt.
The [web component](../overlay_web/src/overlay/web/state.gleam) streams completions and shows the partial text until it is passed to the chat. It runs a batch of tool calls together and returns each result as it finishes. While busy, Enter steers and Alt+Enter queues a follow-up.

## AG-UI

For a local [AG-UI](https://docs.ag-ui.com) server run these commands from `packages/overlay`.

```sh
gleam build --target javascript
bun examples/ag_ui.mjs
```

In another shell send

```sh
curl -N http://127.0.0.1:3030/ -H 'Content-Type: application/json' \
  -d '{"threadId":"demo","runId":"one","state":{},"messages":[{"id":"u1","role":"user","content":"hello"}],"tools":[],"context":[],"forwardedProps":{}}'
```

The [adapter](src/overlay/ag_ui.gleam) accepts a final text user message, performs the chat's actions with a synchronous model and executor, and returns the updated chat with the run, text and tool call events.
The example keeps chats by thread ID in memory and sends one content event per completed reply.
It is a local subset with no authentication, client-side tools, state synchronization or thread eviction.
Use a fresh run ID for each request.

## Cloud

The [session owner](../cloud/src/cloud/compute/agent_session.gleam) is one actor per session that holds the chat.
Each completion and tool call runs in a monitored worker, so the mailbox stays free for input and polls while a request blocks, and a crashed worker fails only its request.
Each tool call is evaluated in a fresh scope.

Readers poll with a `Cursor` and receive the completed history after it, the run in progress, the partial completion and any queued input.
Only completed history is stored. A restored owner starts with a new epoch; a page with `replace` set tells a reader to drop what it has and start again.

To try it with the local cloud services and a scripted model, run these commands from `packages/cloud`.

```sh
bun examples/ollama.mjs
```

In another shell run

```sh
(set -a; source .env.local; set +a; gleam run -m agent_demo)
```
