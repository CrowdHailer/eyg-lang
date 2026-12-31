//// Browser state belongs to a submission, never the organisation, the
//// terminal's persistent EYG scope, or its recorded checkpoints.

import cloud/beam/browser_port
import cloud/box/browser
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
    session: Option(browser_port.Session),
  )
}

pub fn new(context: storage.Context, hub) {
  simplifile.read("policy.eyg")
  |> result.map_error(simplifile.describe_error)
  |> from_policy(context, hub)
}

pub fn from_policy(
  code: Result(String, String),
  context: storage.Context,
  hub,
) {
  Scope(gate: result.try(code, load(_, context, hub)), session: None)
}

fn load(code, context: storage.Context, hub) {
  let state = execute.State(hub, cache.ready(), dict.new(), context.blobs)
  let #(policy, state) =
    execute.load_policy(code, source.Host("policy.eyg"), state)
  result.map(policy, fn(policy) { #(policy, state) })
}

/// Existing terminal effects keep their box-relative path and secret semantics.
/// Only the new Browser effect goes through this additional policy gate.
pub fn dispatch(scope: Scope, label, input, meta: source.Location) {
  case label {
    "Browser" -> {
      let decision = {
        use #(gate, state) <- result.try(scope.gate)
        let #(action, _) =
          policy.decide(gate, label, input, meta)
          |> evaluation.map(Ok)
          |> execute.pure(state)
        action
      }
      case decision {
        Ok(policy.Resume(value)) -> Ok(platform.Resume(value))
        Ok(policy.Perform(interface, rewritten)) -> {
          use action <- result.map(interface.decode(rewritten))
          case action {
            effects.Browser(command) ->
              case browser.request(command) {
                Ok(request) -> platform.Wait(terminals.Browse(Some(request)))
                Error(reason) -> platform.Resume(v.error(v.String(reason)))
              }
            effects.Computer(_) | effects.WasiExec(_) -> platform.Unimplemented
          }
        }
        _ ->
          Ok(platform.Resume(v.error(v.String("Browser policy unavailable"))))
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
  let session = option.lazy_unwrap(scope.session, browser_port.start)
  #(Scope(..scope, session: Some(session)), session)
}

pub fn close(scope: Scope) {
  case scope.session {
    Some(session) -> browser_port.close(session)
    None -> Nil
  }
  Scope(..scope, session: None)
}
