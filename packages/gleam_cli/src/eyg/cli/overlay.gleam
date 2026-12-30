//// Configure the TUI agent and check the code it asks to run.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/check
import eyg/cli/internal/config
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/state
import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import gleam/pair
import gleam/string
import loam/execute
import loam/source as source_io
import loam/system
import overlay/agent
import overlay/config as overlay_config
import overlay/llm/provider
import touch_grass/harness/computer as harness_computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

/// Everything about a session that is fixed when it starts.
pub type Session(eff) {
  Session(
    // These can be removed, they now live on chat.
    // But it requires cleaning up setup which will probably be done after implementing overlay/coder(code)
    llm: provider.Llm,
    provider_context: provider.Context,
    cwd: String,
    policy: policy.Policy(eff, source.Location),
  )
}

fn try(result, state, then) {
  case result {
    Ok(value) -> then(value)
    Error(reason) -> system.Done(#(Error(reason), state))
  }
}

/// Check and evaluate the agent configuration against the host's effect rules.
pub fn setup(
  input: source.Input,
  config: config.Config,
  harness: interface.Harness(harness_computer.Effect, source.Location),
  policy_spec,
  state: execute.State,
) -> system.Effect(
  #(Result(Session(harness_computer.Effect), String), execute.State),
) {
  use loaded <- system.then(source_io.load(input))
  use #(source, cwd) <- try(loaded, state)

  let context =
    infer.pure()
    // The policy is evaluated outside the policy and can access any effect
    |> infer.with_effects(interface.types(harness))
    |> infer.with_expected_type(overlay_config.type_(policy_spec))

  // TODO this analysis should return updated state
  use #(_type, _, errors, _) <- system.then(check.check_from(
    source,
    cwd,
    context,
    state,
  ))
  use Nil <- try(
    case errors {
      [] -> Ok(Nil)
      _ -> Error(list.map(errors, check.render_error) |> string.join("\n"))
    },
    state,
  )

  use #(result, state) <- system.then(execute.block(source, [], state))
  case result {
    Ok(#(Some(user_config), _)) ->
      case overlay_config.cast(user_config, policy_spec) {
        Ok(user_config) -> {
          let session =
            Session(
              llm: user_config.llm,
              provider_context: provider.Context(
                system_prompt: agent.system_prompt(
                  config.client.origin,
                  // use the agent harness because the prompt should talk about effects that can't be used
                  list.map(policy_spec, pair.first),
                ),
                tools: agent.tools(),
              ),
              cwd:,
              policy: user_config.policy,
            )

          system.Done(#(Ok(session), state))
        }
        Error(reason) ->
          #(
            Error(execute.render_error(reason, source.1, state.Empty, cwd)),
            state,
          )
          |> system.Done
      }
    Ok(#(None, _)) ->
      #(
        Error(execute.render_error(break.Vacant, source.1, state.Empty, cwd)),
        state,
      )
      |> system.Done
    Error(#(reason, location, _, k)) ->
      #(Error(execute.render_error(reason, location, k, cwd)), state)
      |> system.Done
  }
}

/// The code checked and started with the session's policy, it stops at the first effect the policy passes.
pub fn start(
  session: Session(harness_computer.Effect),
  code: String,
  eyg_state: execute.State,
) {
  case source.parse_input(code, source.Stdin) {
    Ok(source) -> {
      use errors <- system.map(type_check(session, source, eyg_state))
      case errors {
        [] -> {
          block.execute(source, [])
          |> evaluation.await
          |> policy.apply_policy(session.policy, session.cwd)
          |> Ok
        }
        [first, ..] -> Error(check.render_error(first))
      }
    }
    Error(reason) -> system.Done(Error(reason))
  }
}

fn type_check(session: Session(_), source, eyg_state) {
  let context =
    infer.pure()
    |> infer.with_effects(interface.types(
      dict.values(session.policy) |> list.map(fn(i) { i.interface }),
    ))
  use #(_, _, errors, _) <- system.map(check.check_from(
    source,
    session.cwd,
    context,
    eyg_state,
    // Don't use check_from instead expose the lookup function from check so reference lookup is reusable.
  ))
  errors
}
