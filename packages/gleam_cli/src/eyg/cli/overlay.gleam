//// Configure the TUI agent and check the code it asks to run.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/check
import eyg/cli/internal/roles
import eyg/interpreter/block
import eyg/interpreter/evaluation
import gleam/option.{type Option, None, Some}
import loam/execute
import loam/system
import overlay/agent
import overlay/llm/provider
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

pub type Session {
  Session(cwd: String, role: Option(roles.Role))
}

fn gates(session: Session) {
  case session.role {
    None -> policy.unrestricted(computer.effects())
    Some(role) -> role.policy
  }
}

pub fn context(session: Session, origin) {
  let effects = policy.interfaces(gates(session))
  provider.Context(
    system_prompt: agent.system_prompt(origin, effects)
      <> "\nActive role: "
      <> roles.name(session.role),
    tools: agent.tools(),
  )
}

/// The code checked and started with the session's policy, it stops at the first effect the policy passes.
pub fn start(session: Session, code: String, eyg_state: execute.State) {
  case source.parse_input(code, source.Stdin) {
    Ok(source) -> {
      let policy = gates(session)
      let context =
        infer.pure()
        |> infer.with_effects(interface.types(policy.interfaces(policy)))
      use #(_, _, errors, _) <- system.map(check.check_from(
        source,
        session.cwd,
        context,
        eyg_state,
      ))
      case errors {
        [] -> {
          block.execute(source, [])
          |> evaluation.await
          |> policy.apply_policy(policy, session.cwd)
          |> Ok
        }
        [first, ..] -> Error(check.render_error(first))
      }
    }
    Error(reason) -> system.Done(Error(reason))
  }
}
