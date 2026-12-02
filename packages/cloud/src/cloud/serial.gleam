//// A process for each key, such as a box or a terminal, that runs functions on its state one at a time.
//// The processes are kept by a reki registry, which starts the process for a key that has none.

import gleam/erlang/process.{type Subject}
import gleam/otp/actor
import reki

/// The processes by key, each holds a state of type `s`.
pub type Registry(s) =
  reki.Registry(String, fn(s) -> s)

pub fn start() -> Result(actor.Started(Registry(s)), actor.StartError) {
  reki.start(reki.new())
}

/// The process for the key, started with the `initial` state if there is none.
/// A process that was just stopped can still be listed until the registry notices,
/// so one that is not alive is looked up again.
pub fn lookup(
  registry: Registry(s),
  key: String,
  initial: fn() -> s,
) -> Subject(fn(s) -> s) {
  lookup_alive(registry, key, initial, 100)
}

fn lookup_alive(registry, key, initial, attempts) {
  let assert Ok(subject) =
    reki.lookup_or_start(registry, key, fn(_) { serve(initial()) })
  case process.subject_owner(subject) {
    Ok(pid) ->
      case process.is_alive(pid) || attempts == 0 {
        True -> subject
        False -> {
          process.sleep(1)
          lookup_alive(registry, key, initial, attempts - 1)
        }
      }
    Error(Nil) -> subject
  }
}

fn serve(state) {
  actor.new(state)
  |> actor.on_message(fn(state, then) { actor.continue(then(state)) })
  |> actor.start
}

/// Run `then` in the process, nothing else runs there until it returns.
/// It is an error if the process stops, such as when it is halted, or `then` does not return within the timeout.
pub fn call(
  process: Subject(fn(s) -> s),
  timeout: Int,
  then: fn(s) -> #(s, a),
) -> Result(a, Nil) {
  let assert Ok(pid) = process.subject_owner(process)
  let monitor = process.monitor(pid)
  let reply = process.new_subject()
  process.send(process, fn(state) {
    let #(state, value) = then(state)
    process.send(reply, value)
    state
  })
  let returned =
    process.new_selector()
    |> process.select_map(reply, Ok)
    |> process.select_specific_monitor(monitor, fn(_) { Error(Nil) })
    |> process.selector_receive(timeout)
  process.demonitor_process(monitor)
  case returned {
    Ok(returned) -> returned
    Error(Nil) -> Error(Nil)
  }
}
