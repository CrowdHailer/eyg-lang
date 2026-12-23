//// This module is the effectful implementation of the tool calls available to overlay.
//// The state passed to each tool call is a cache of state that is reusable between tool calls.
//// Currently this state is only used for keeping access tokens for authenticated calls to API's
//// The state is currently a bun specific implementation however as it is scoped to tool calls it could be moved to overlay
//// Moving the full application state to overlay core is a bad idea, because we want to track different state when streaming
//// vs using The Elm Architecture in a Lustre web app.
//// 
//// The code execution tool is defined sans io using an effect type defined in this project.
//// The other tools could use the same effect logic, this is probably a good idea once we start applying policies for which files can be read.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/cli/check
import eyg/cli/internal/config
import eyg/cli/internal/terminal
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/state
import gleam/dict
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/pair
import gleam/string
import gleam_community/ansi
import loam/execute
import loam/platform/computer
import loam/source as source_io
import loam/system
import midas/continuation.{type Continuation as K}
import overlay/agent
import overlay/chat
import overlay/config as overlay_config
import overlay/llm/provider
import overlay/tools/run
import touch_grass/harness/computer as harness_computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

// I don't need to implement streaming but if so that goes at the loam level
// the tools module in overlay web should be reusable
// policy is read as part of config, which can read files and effects. policy is pure

// Env should be readable on startup
/// Everything about a session that is fixed when it starts.
pub type Session(eff) {
  Session(
    // These can be removed, they now live on chat.
    // But it requires cleaning up setup which will probably be done after implementing overlay/coder(code)
    llm: provider.Llm,
    provider_context: provider.Context,
    cwd: String,
    policy: policy.Policy(eff, source.Location),
    context: cache.Module(source.Location),
    styled: Bool,
  )
}

// Move with_variable and with_scope to analysis
// check should be on run/script/shell etc and test the right things
// --no-check can be an option
// pass in a policy should be possible in other commands such as REPL etc
// Safety in the language i.e. sandbox 
// policy can have a debug effect during running it so we can see what's happening.
// type check some new code and then eval returns Effect(value, resume)
// This is the API choices such as use of types around eval can setup what's passed in.
// TODO relative imports and file lookup
pub fn execute(
  input: source.Input,
  config: config.Config,
) -> system.Effect(Result(Int, String)) {
  let state = execute.State(config.client.origin, cache.empty())
  use #(result, state) <- system.then(setup(
    input,
    config,
    computer.effects(),
    harness_computer.policy_spec(),
    state,
  ))
  use session <- system.try(result)
  let conversation = chat.new(session.llm, session.provider_context)
  use Nil <- system.then(outer_loop(session, state, conversation, 0))
  Ok(0) |> system.Done
}

fn try(result, state, then) {
  case result {
    Ok(value) -> then(value)
    Error(reason) -> system.Done(#(Error(reason), state))
  }
}

/// Setup the chat session.
/// The `Session` contains all information that is constant over the conversation
/// 
/// The `config` arg could be broken down as not that many parts are needed
/// The harness and rule_mappings are passed in to make building other CLI tools easier
pub fn setup(
  input: source.Input,
  config: config.Config,
  harness: interface.Harness(harness_computer.Effect, source.Location),
  policy_spec,
  state: execute.State,
) -> system.Effect(
  #(Result(Session(harness_computer.Effect), String), execute.State),
) {
  use cwd <- system.then(system.cwd())
  use cwd <- try(cwd, state)
  use input <- try(source.normalize_input(cwd, input), state)
  use code <- system.then(source_io.read_input(input))
  use code <- try(code, state)
  use source <- try(source.parse_input(code, input), state)

  let context =
    infer.pure()
    // The policy is evaluated outside the policy and can access any effect
    |> infer.with_effects(interface.types(harness))
  let #(expected, context_type, bindings) =
    overlay_config.type_(policy_spec, context.level, context.bindings)
  let context =
    infer.Context(..context, bindings:)
    |> infer.with_expected_type(expected)

  // TODO this analysis should return updated state
  use #(_type, _, errors, analysis) <- system.then(check.check_from(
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

  let context_poly = {
    let mono = binding.resolve(context_type, analysis.bindings)
    binding.gen(mono, 0, analysis.bindings)
  }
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
                  user_config.readme,
                ),
                tools: agent.tools(),
              ),
              cwd:,
              policy: user_config.policy,
              context: cache.Module(
                value: user_config.context,
                type_: context_poly,
              ),
              styled: config.styled,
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

/// A chat based outer loop, this is the layer that a ralph loop would replace
fn outer_loop(
  session: Session(harness_computer.Effect),
  eyg_state: execute.State,
  state: chat.Chat,
  counter: Int,
) -> system.Effect(Nil) {
  use read <- system.then(input(session.styled, ">>>", "send a message"))
  case read {
    Error(Nil) | Ok("") -> system.Done(Nil)
    Ok(text) -> {
      let assert Ok(#(state, counter, actions)) =
        chat.prompt(state, text, counter)
        as "prompt is not empty"
      use #(state, counter, eyg_state) <- system.then(inner_loop(
        session,
        eyg_state,
        state,
        counter,
        actions,
      ))
      // A failed completion is reported. The next prompt continues from the
      // turns that completed, so the user can try again.
      use Nil <- system.then(case state.status {
        chat.Failed(reason:, ..) ->
          system.stdout(
            terminal.style(session.styled, ansi.red, reason) <> "\n",
          )
        chat.Ready | chat.Running(..) -> system.Done(Nil)
      })
      outer_loop(session, eyg_state, state, counter)
    }
  }
}

fn input(
  noninteractive: Bool,
  prompt: String,
  placeholder: String,
) -> system.Effect(Result(String, Nil)) {
  let prompt = case noninteractive {
    // The placeholder is overwritten as the user types.
    True -> {
      let prompt = ansi.bold(ansi.yellow(prompt))
      prompt <> " " <> ansi.dim(placeholder) <> "\r" <> prompt <> " "
    }
    False -> prompt <> " "
  }
  use return <- system.map(system.prompt(prompt))
  case return {
    Ok(line) -> Ok(string.trim_end(line))
    Error(reason) -> Error(reason)
  }
}

/// Perform the chat's actions until there are none, the run has then ended.
/// Tool calls are executed in order.
pub fn inner_loop(
  session: Session(harness_computer.Effect),
  eyg_state: execute.State,
  state: chat.Chat,
  counter: Int,
  actions: List(agent.TurnAction),
) -> system.Effect(#(chat.Chat, Int, execute.State)) {
  case actions {
    [] -> system.Done(#(state, counter, eyg_state))
    [agent.CompleteAfter(ref:, thread:), ..rest] -> {
      use result <- system.then(provider.completion(
        state.llm,
        state.context,
        thread,
        fetch,
      )(system.Done))
      use Nil <- system.then(case result {
        Ok(completion) -> system.stdout(completion.content)
        Error(_) -> system.Done(Nil)
      })
      let #(state, counter, new) = chat.from_llm(state, #(ref, result), counter)
      inner_loop(session, eyg_state, state, counter, list.append(rest, new))
    }
    [agent.ProcessToolCall(ref:, source:, ..), ..rest] -> {
      use #(text, eyg_state) <- system.then(execute_code(
        session,
        source,
        eyg_state,
      ))
      let #(state, counter, new) =
        chat.from_evaluation(state, ref, text, counter)
      inner_loop(session, eyg_state, state, counter, list.append(rest, new))
    }
  }
}

fn fetch(
  request,
) -> K(system.Effect(_), Result(response.Response(BitArray), _)) {
  system.Fetch(request, _)
}

// ---------------------------- toools

fn execute_code(
  session: Session(harness_computer.Effect),
  code: String,
  eyg_state: execute.State,
) -> system.Effect(#(String, execute.State)) {
  use Nil <- system.then(system.stdout(log_line(session.styled, code)))
  use #(result, eyg_state, output) <- system.then(check_and_execute(
    session,
    code,
    eyg_state,
  ))
  let result = case result {
    // current state is not used by the CLI implementation, this will need to change.
    Ok(#(Some(value), _)) -> Ok(run.report(output, agent.inspect_result(value)))
    Ok(#(None, _)) -> Ok(run.report(output, ""))
    Error(reason) -> Error(run.report(output, reason))
  }
  use Nil <- system.then(system.stdout(log_result(session.styled, result)))
  let text = case result {
    Ok(text) | Error(text) -> text
  }
  system.Done(#(text, eyg_state))
}

fn log_line(noninteractive, code) {
  terminal.style(noninteractive, ansi.bg_bright_green, "Executing EYG code.")
  <> "\n"
  <> terminal.style(noninteractive, ansi.dim, code)
}

/// Summarise a tool call result so the user can see what the agent saw.
fn log_result(noninteractive, result: Result(String, String)) -> String {
  case result {
    Ok(text) ->
      terminal.style(noninteractive, ansi.green, "ok ")
      <> terminal.style(noninteractive, ansi.dim, truncate(text))
    Error(reason) ->
      terminal.style(noninteractive, ansi.red, "error ")
      <> terminal.style(noninteractive, ansi.dim, truncate(reason))
  }
}

fn truncate(text) {
  case string.length(text) > 500 {
    True -> string.slice(text, 0, 500) <> "..."
    False -> text
  }
}

pub fn check_and_execute(
  session: Session(harness_computer.Effect),
  code: String,
  eyg_state: execute.State,
) -> system.Effect(#(Result(_, String), execute.State, List(String))) {
  use started <- system.then(start(session, code, eyg_state))
  case started {
    Ok(work) -> {
      use #(result, state) <- system.map(execute.loop(
        work,
        eyg_state,
        expression.resume,
      ))
      let result = case result {
        Ok(value) -> Ok(value)
        Error(#(reason, location, _env, k)) ->
          Error(execute.render_error(reason, location, k, session.cwd))
      }
      // "TODO capture logs with a pure middleware like apply policy",
      #(result, state, [])
    }
    Error(reason) -> system.Done(#(Error(reason), eyg_state, []))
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
          let scope = [#("context", session.context.value)]
          block.execute(source, scope)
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
  let base =
    infer.pure()
    |> infer.with_effects(interface.types(
      dict.values(session.policy) |> list.map(fn(i) { i.interface }),
    ))
  // this is an infer context
  let context =
    infer.Context(..base, env: [#("context", session.context.type_), ..base.env])
  use #(_, _, errors, _) <- system.map(check.check_from(
    source,
    session.cwd,
    context,
    eyg_state,
    // Don't use check_from instead expose the lookup function from check so reference lookup is reusable.
  ))
  errors
}
