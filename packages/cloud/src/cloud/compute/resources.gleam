//// A submission owns its resource session. Only the live worker knows
//// how to acquire its box's display. No request is replayed from storage.

import cloud/beam/box_session
import cloud/compute/effects
import cloud/compute/execute
import cloud/compute/platform
import cloud/storage
import cloud/storage/data/terminals
import eyg/hub/cache
import eyg/interpreter/evaluation
import eyg/interpreter/value as v
import gleam/dict
import gleam/option.{type Option, None, Some}
import gleam/result
import simplifile
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

pub opaque type Scope {
  Scope(
    gate: Result(#(execute.Policy, execute.State), String),
    start: fn() -> box_session.Session,
    session: Option(box_session.Session),
  )
}

pub fn new(context: storage.Context, hub, box_id: String) {
  let scope =
    simplifile.read("policy.eyg")
    |> result.map_error(simplifile.describe_error)
    |> from_policy(context, hub)
  let organisation = context.organisation
  Scope(..scope, start: fn() { box_session.start_box(organisation, box_id) })
}

pub fn from_policy(
  code: Result(String, String),
  context: storage.Context,
  hub,
) {
  Scope(
    gate: result.try(code, load(_, context, hub)),
    start: box_session.start,
    session: None,
  )
}

fn load(code, context: storage.Context, hub) {
  let state = execute.State(hub, cache.ready(), dict.new(), context.blobs)
  let #(policy, state) =
    execute.load_policy(code, source.Host("policy.eyg"), state)
  result.map(policy, fn(policy) { #(policy, state) })
}

/// Existing terminal effects keep their box-relative path and secret semantics.
/// Session resources share this additional policy gate and the same session.
pub fn dispatch(scope: Scope, label, input, meta: source.Location) {
  case label {
    "Browser"
    | "Screen"
    | "SpawnWasm"
    | "SpawnWindow"
    | "ProcessRead"
    | "ProcessWrite"
    | "ProcessStop" -> {
      let decision = {
        use #(gate, state) <- result.try(scope.gate)
        let #(action, _) =
          policy.decide_host(gate, label, input, meta, "/")
          |> evaluation.map(Ok)
          |> execute.pure(state)
        result.map(action, fn(action) { #(gate, action) })
      }
      case decision {
        Ok(#(_, policy.Resume(value))) -> Ok(platform.Resume(value))
        Ok(#(gate, policy.Perform(interface, rewritten))) -> {
          use action <- result.map(interface.decode(rewritten))
          case action {
            effects.SpawnWasm(guest, window) ->
              platform.approved_spawn(gate, guest, window, meta)
            _ ->
              case effects.session_request(action) {
                Ok(request) ->
                  platform.Wait(terminals.SessionCommand(Some(request)))
                Error(reason) -> platform.Resume(v.error(v.String(reason)))
              }
          }
        }
        _ ->
          Ok(platform.Resume(v.error(v.String(label <> " policy unavailable"))))
      }
    }
    _ ->
      result.map(interface.cast(effects.all(), label, input), platform.perform(
        _,
        meta.origin,
      ))
  }
}

/// The terminal owns the session. Short-lived asynchronous tasks borrow it.
pub fn acquire(scope: Scope) {
  let session = option.lazy_unwrap(scope.session, scope.start)
  #(Scope(..scope, session: Some(session)), session)
}

pub fn close(scope: Scope) {
  case scope.session {
    Some(session) -> box_session.close(session)
    None -> Nil
  }
  Scope(..scope, session: None)
}
