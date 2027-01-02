import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/internal/roles
import eyg/interpreter/block
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import gleam/dict
import gleam/option.{type Option, None, Some}
import loam/check
import loam/execute
import loam/system
import touch_grass/abort
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

/// Common context for any code running in the CLI
/// Adopting a role has the same effect for all shell and agent commands
/// 
/// The runtime only really depends on the policy not role,
/// however it is useful for presenting the policy to keep the role.
pub type Context {
  Context(cwd: String, role: Option(roles.Role), host: system.Host)
}

/// Run a block with the CLI's effect handlers and return its scope and cache.
pub fn block(source, scope, context: Context, state: execute.State) {
  let work = block.execute(source, scope) |> evaluation.await
  case context.role {
    None -> execute.with_effects(work, state, block.resume, interfaces(context))
    Some(_) ->
      work
      |> policy.apply_policy(policy(context), context.cwd)
      |> execute.effectful(state, expression.resume)
  }
}

pub fn policy(context: Context) {
  let gates = case context.role {
    None -> policy.unrestricted(computer.effects())
    Some(role) -> role.policy
  }
  case context.host {
    system.Local -> gates
    system.Workspace(..) -> dict.delete(gates, "Exec")
  }
}

pub fn interfaces(context: Context) {
  case context.role, context.host {
    None, system.Local -> computer.effects()
    _, _ -> policy.interfaces(policy(context))
  }
}

// TODO remove the need for special handling of abort.
pub fn effect_types(context) {
  [
    #(abort.label, #(abort.lift(), abort.lower())),
    ..interface.types(interfaces(context))
  ]
}

/// For hosts that handle effects one at a time, such as the structural shell.
pub fn decide(context: Context, label, input, location, state) {
  let gate =
    policy.decide_host(policy(context), label, input, location, context.cwd)
  use #(action, _) <- system.map(execute.pure(gate, state, expression.resume))
  action
}

/// The code checked and started with the session's policy, it stops at the first effect the policy passes.
pub fn start_code(context: Context, code: String, eyg_state: execute.State) {
  case source.parse_input(code, source.Stdin) {
    Ok(source) -> start_source(source, context, eyg_state)
    Error(reason) -> system.Done(Error(reason))
  }
}

pub fn start_source(source, context: Context, eyg_state) {
  use #(_, _, errors, _) <- system.map(check.check_from(
    source,
    context.cwd,
    inference(context),
    eyg_state,
  ))
  start_checked(source, context, errors)
}

// TODO this should be removed when everything uses the same reference loading
pub fn inference(context) {
  infer.pure() |> infer.with_effects(effect_types(context))
}

// TODO remove when standard approach exists for starting
pub fn start_checked(source, context: Context, errors) {
  case errors {
    [] -> {
      block.execute(source, [])
      |> evaluation.await
      |> policy.apply_policy(policy(context), context.cwd)
      |> Ok
    }
    [first, ..] -> Error(check.render_error(first))
  }
}
