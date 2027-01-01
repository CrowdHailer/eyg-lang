//// Configure the TUI agent and check the code it asks to run.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/check
import eyg/cli/internal/roles
import eyg/interpreter/block
import eyg/interpreter/evaluation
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

// TODO remove this as we should pass around and optional policy for more efficient running of the unrestricted case
pub fn policy(context: Context) {
  case context.role {
    None -> policy.unrestricted(computer.effects())
    Some(role) -> role.policy
  }
}

/// The code checked and started with the session's policy, it stops at the first effect the policy passes.
pub fn start_code(context: Context, code: String, eyg_state: execute.State) {
  case source.parse_input(code, source.Stdin) {
    Ok(source) -> start_source(source, context, eyg_state)
    Error(reason) -> system.Done(Error(reason))
  }
}

pub fn start_source(source, context, eyg_state) {
  let policy = policy(context)
  let infer_context =
    infer.pure()
    |> infer.with_effects(interface.types(policy.interfaces(policy)))
  use #(_, _, errors, _) <- system.map(check.check_from(
    source,
    context.cwd,
    infer_context,
    eyg_state,
  ))
  case errors {
    [] -> {
      block.execute(source, [])
      |> evaluation.await
      |> policy.apply_policy(policy, context.cwd)
      |> Ok
    }
    [first, ..] -> Error(check.render_error(first))
  }
}
