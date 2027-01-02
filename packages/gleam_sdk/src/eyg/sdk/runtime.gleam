import eyg/analysis/inference/levels_j/contextual as infer
import eyg/interpreter/block
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/sdk/check
import gleam/option.{type Option, None, Some}
import loam/execute
import loam/system
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/role
import touch_grass/source

pub type Role =
  role.Role(computer.Effect, source.Location)

/// Common context for any code running on a computer.
/// Adopting a role has the same effect for all shell and agent commands
/// 
/// The runtime only really depends on the policy not role,
/// however it is useful for presenting the policy to keep the role.
pub type Context {
  Context(cwd: String, role: Option(Role))
}

/// Run a block with the computer's effect handlers and return its scope and cache.
pub fn block(source, scope, context: Context, state: execute.State) {
  let work = block.execute(source, scope) |> evaluation.await
  case context.role {
    None -> execute.effectful(work, state, block.resume)
    Some(role) ->
      work
      |> policy.apply_policy(role.policy, context.cwd)
      |> execute.effectful(state, expression.resume)
  }
}

// TODO remove this as we should pass around and optional policy for more efficient running of the unrestricted case
pub fn policy(context: Context) {
  case context.role {
    None -> policy.unrestricted(computer.effects())
    Some(role) -> role.policy
  }
}

pub fn interfaces(context: Context) {
  case context.role {
    None -> computer.effects()
    Some(role) -> policy.interfaces(role.policy)
  }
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
  use #(_, _, errors, analysis) <- system.map(check.check_from(
    source,
    context.cwd,
    inference(context),
    eyg_state,
  ))
  start_checked(source, context, errors, analysis, eyg_state)
}

// TODO this should be removed when everything uses the same reference loading
pub fn inference(context) {
  infer.pure() |> infer.with_effects(interface.types(interfaces(context)))
}

// TODO remove when standard approach exists for starting
pub fn start_checked(source, context: Context, errors, analysis, eyg_state) {
  case errors {
    [] -> {
      block.execute(source, [])
      |> evaluation.await
      |> policy.apply_policy(policy(context), context.cwd)
      |> Ok
    }
    _ ->
      check.render_errors(errors, analysis, inference(context), eyg_state)
      |> Error
  }
}
