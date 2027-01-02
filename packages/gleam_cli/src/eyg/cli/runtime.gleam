import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/internal/roles
import eyg/interpreter/block
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import gleam/list
import gleam/option.{type Option, None, Some}
import loam/check
import loam/execute
import loam/system
import loam/workspace
import touch_grass/abort
import touch_grass/exec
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
  Context(
    cwd: String,
    role: Option(roles.Role),
    workspace: Option(workspace.Workspace),
  )
}

/// Everything that is performed for a program, or to load it, has to be confined.
pub fn confine(effect, workspace) {
  case workspace {
    None -> effect
    Some(workspace) -> workspace.confine(effect, workspace)
  }
}

/// Whether a program can do everything the user can.
pub fn unrestricted(context: Context) {
  context.role == None && context.workspace == None
}

/// Run a block with the CLI's effect handlers and return its scope and cache.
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
  let interfaces = case context.role {
    None -> computer.effects()
    Some(role) -> policy.interfaces(role.policy)
  }
  case context.workspace {
    None -> interfaces
    Some(_) -> list.filter(interfaces, fn(effect) { effect.name != exec.label })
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
