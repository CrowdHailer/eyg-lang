# One UI, a base loop and three coordination models

Open the [offline walkthrough](../../guides/coordination.html). To run the
actual programs from the repository root with Gleam and Bun:

```sh
(cd packages/gleam_cli && gleam build --target javascript)
bun examples/concurrency/demo.mjs
bun test examples/concurrency/runtime.test.mjs
```

The demo starts a delayed loopback HTTP endpoint. Each UI runs a one-second
clock and a 2.5-second HTTP fetch concurrently. `j` moves down, `r` reloads,
`c` cancels the fetch and `q` closes all four. While loading, press `p` to
defer OTP fetch replies and `v` to hide the signal view's data. Move, wait for the
RTIC side to finish, then press `p` and `v` again. The same response becomes
visible for different reasons: a deferred message vs. a retained value. The
clock keeps running in each case.

## A shared message type

Start with [the base loop](base.eyg). A job is an EYG function from unit to
a message. It can capture values and perform `Fetch` and `Sleep` in any order.
Only its final value becomes the `result` field of a reply. For example:

```eyg
let load = (_) -> { Fetched(perform Fetch(request)) }
let clock = (_) -> { Tick(perform Sleep(1000)) }
let timer = perform Start(clock)
let download = perform Start(load)
perform Ready({})
```

This waits for the first available batch, not necessarily both results. In
the demo each loop starts its clock once, starts a fetch on `r` (sent at
launch), and schedules another sleep only when it handles a `Tick`.

```text
Start : ({} <Fetch, Sleep> -> t) -> Ref
Ready : {} -> List(Key(String) | Reply({ref: Ref, result: t})
                  | Down({ref: Ref, reason: String}))
t     = Fetched(Result(Response, String)) | Tick({})
```

The example [type context](types.mjs) checks each module before evaluation.
It makes one fresh variable `t` per application and uses it in both effect
signatures. Within one effect row, repeated `Start` calls must agree. The two
different labels `Start` and `Ready` would otherwise be inferred independently.
Plain `eyg check` on an exported function alone does not assert that link.
Raw `Integer` and `String` returns clash; distinct tagged cases can form a
single union. `Ref` is a session-local integer in this runner.

## What had to be in the host?

Six independent reductions started with mailboxes, priorities, reactive reads,
rendezvous, futures and transactional retry respectively. They converged on
independent external progress plus reliable delivery of identifiable events.
This is a sufficiency result for a single cooperative host with finite input
batches. It does not prove minimality across all possible execution models.

The [host](runtime.mjs) uses EYG's existing interpreter and the CLI's HTTP
codec. Four experimental effects cross that boundary:

| Effect | Contract |
| --- | --- |
| `Start(job)` | Start a unit-taking EYG computation and return a fresh session-local reference. |
| `Ready({})` | Suspend until any input or completion is ready. Take the ordered, nonempty batch of queued events. |
| `Stop(ref)` | Best-effort cancellation of a task, including the current timer or HTTP request. A late event is still possible. |
| `Draw(ui)` | Ordinary output: publish a snapshot to the terminal driver. |

`Start` and `Ready` are the coordination pair. A synchronous `Fetch` alone
would suspend the UI's only evaluation. `Ready` must retain arrivals between
waits: checking for an empty queue and parking the continuation happen in
one host turn. A callback-based interface could push the same events instead.
Identities can also live in the library. The host knows how to start a job but
has no mailbox, priority or dependency tracking policy.

Events are `Key(code)`, `Reply({ref, result})` and `Down({ref, reason})`.
A network error is a normal `Reply` carrying `Fetched(Error(reason))`. `Down`
reports a task failure such as a malformed request. Only the matching `Pending(ref)`
can commit a fetch result. Dropping an ID is logical cancellation; aborting a request
can save resources but cannot undo an HTTP operation already processed.
Closing a session aborts its outstanding jobs and discards events.

## What belongs in the application?

| EYG policy | What it implements | Reload during a fetch |
| --- | --- | --- |
| [Base](base.eyg) | Fold the batch in arrival order. Update the line, ticks and fetch state directly. | Replace the reference. |
| [Erlang/OTP](otp.eyg) | Selective receive: defer `Fetched` while still processing keys and `Tick`. | Replace the reference; let the old work finish. |
| [RTIC](rtic.eyg) | One load slot and one clock slot; process all keys before completions in a batch. | Reject a second activation. |
| [Solid-style signals](signals.eyg) | Track reads of ticks and visible data independently, coalescing writes before rendering. | Stop the old request and start a new one. |

If a reply is queued before `c`, but both are dispatched in the same batch,
the mailbox and signal examples apply the reply first. The RTIC example
processes cancellation first. Priority cannot undo an already committed result.
The tests replay all five slide schedules against the interpreter, including
a transport that deliberately completes after cancellation.

These are small adaptations of [selective receive](https://www.erlang.org/doc/system/expressions.html#receive),
[RTIC task admission](https://rtic.rs/2/book/en/by-example/software_tasks.html)
and [fine-grained reactivity](https://docs.solidjs.com/advanced-concepts/fine-grained-reactivity).
The examples use one mailbox, two fixed task priorities and one reactive observer.
They do not implement process isolation, real-time preemption or a general memo
graph. Long computations must yield to the host. The demo assumes modest
input rates; an unbounded skipped mailbox or repeated overlapping requests need
an explicit capacity policy in a long-lived application.
