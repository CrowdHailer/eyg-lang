import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/check
import eyg/cli/internal/roles
import eyg/interpreter/block
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import gleam/option.{type Option, None, Some}
import loam/execute
import loam/system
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
  Context(cwd: String, role: Option(roles.Role))
}

/// Run a block with the CLI's effect handlers and return its scope and cache.
pub fn block(source, scope, context: Context, state: execute.State) {
  case context.role {
    None -> execute.block(source, scope, state)
    Some(role) ->
      block.execute(source, scope)
      |> evaluation.await
      |> policy.apply_policy(role.policy, context.cwd)
      |> execute.loop(state, expression.resume)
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
  policy.decide_host(policy(context), label, input, location, context.cwd)
  |> resolve_gate(state)
}

// A gate can import helpers, but it cannot perform effects of its own.
fn resolve_gate(step, state) {
  case step {
    evaluation.Done(action) -> system.Done(action)
    evaluation.Conclude(debug, resume) -> {
      use #(result, state) <- system.then(execute.pure_loop(Error(debug), state))
      resolve_gate(resume(result), state)
    }
  }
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
  infer.pure() |> infer.with_effects(interface.types(interfaces(context)))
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
