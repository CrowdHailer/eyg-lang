//// The cloud adapter for Overlay's sequential completion/tool loop.
////
//// `box_prompt` is what a chat's llm is told about the box, see `cloud/assistance/chat`.

import cloud/compute/execute
import cloud/system
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/string
import midas/continuation
import midas/effect
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/tool
import overlay/tools/run
import touch_grass/policy
import unixfs/mfs

/// Everything about an agent session that is fixed when it starts.
pub type Session {
  Session(
    llm: provider.Llm,
    fetch: fn(request.Request(BitArray)) ->
      Result(response.Response(BitArray), effect.FetchError),
  )
}

pub fn setup(llm: provider.Llm) -> Session {
  Session(llm:, fetch: fn(request) { system.fetch(request)(fn(x) { x }) })
}

fn system_prompt(hub, policy: execute.Policy) {
  agent.system_prompt(hub, policy.interfaces(policy))
  <> "\n\nThe working directory is /. Files belong to this conversation and are shared with direct code execution. Relative imports are unavailable; use ReadFile to inspect files. Env reads configured workspace secrets and returns Some(value) or None({}) when missing. Respond using the chat platform's Markdown formatting."
}

/// What a chat's llm is told, the code of each tool call runs in a terminal of the box with the policy.
pub fn box_prompt(hub, policy: execute.Policy) {
  agent.system_prompt(hub, policy.interfaces(policy))
  <> "\n\nThe working directory is / of a box, a file system that other chats and terminals in the box also change. Changes to .eyg files are only kept if every module in the box type checks. Relative imports load modules from these files. Env reads the organisation's secrets and returns Some(value) or None({}) when missing. Each tool call runs in a new terminal, with the access the box's policy for the chat gives at the time. To run code on a schedule add a field to the schedules record of /_box/config.eyg, each field is a schedule with a cron expression in UTC and a run function called with an empty record, such as {schedules: {daily: {cron: \"0 8 * * *\", run: import \"../daily.eyg\"}}}."
}

/// History is newest-first, matching the CLI loop. Keep completed tool results
/// even if a subsequent request fails: their filesystem effects have happened.
pub fn inner_loop(
  session: Session,
  eyg_state: execute.State,
  policy: execute.Policy,
  history: chat.History,
  files: mfs.Entry,
  emit: fn(execute.Output) -> Nil,
) -> #(chat.History, execute.State, mfs.Entry) {
  let completion =
    provider.completion(
      session.llm,
      system_prompt(eyg_state.origin, policy),
      list.reverse(history),
      agent.tools(),
      fn(request) { continuation.return(session.fetch(request)) },
    )(fn(x) { x })
  case completion {
    Error(reason) -> {
      emit(execute.StandardError(reason))
      #(history, eyg_state, files)
    }
    Ok(completion) -> {
      case string.trim(completion.content) {
        "" -> Nil
        _ -> emit(execute.StandardOut(completion.content))
      }
      let history = [chat.from_completion(completion), ..history]
      case completion.tool_calls {
        [] -> #(history, eyg_state, files)
        calls -> {
          let #(history, eyg_state, files) =
            list.fold(calls, #(history, eyg_state, files), fn(acc, call) {
              let #(history, eyg_state, files) = acc
              let #(result, eyg_state, files) =
                execute_call(call.function, eyg_state, policy, files, emit)
              #(
                [result_to_message(call.id, result), ..history],
                eyg_state,
                files,
              )
            })
          inner_loop(session, eyg_state, policy, history, files, emit)
        }
      }
    }
  }
}

fn result_to_message(
  call_id: String,
  result: Result(tool.Return, String),
) -> chat.Message(a) {
  case result {
    Ok(tool.Return(text, images)) ->
      chat.ToolResultMessage(
        tool_call_id: call_id,
        text: agent.tool_result_text(text),
        images:,
      )
    Error(reason) ->
      chat.ToolResultMessage(
        tool_call_id: call_id,
        text: agent.tool_result_text(reason),
        images: [],
      )
  }
}

fn execute_call(call, eyg_state, policy, files, emit) {
  let tool.FunctionCall(name, arguments) = call
  case agent.cast_tool_call(name, arguments) {
    Error(reason) -> #(
      Error(agent.describe_failure(reason, name, arguments)),
      eyg_state,
      files,
    )
    Ok(agent.EvaluateStringCode(code)) -> {
      let #(result, eyg_state, files, output) =
        execute.run(code, eyg_state, policy, files, emit)
      let result = case result {
        Ok(text) -> Ok(tool.Return(run.report(output, text), []))
        Error(reason) -> Error(run.report(output, reason))
      }
      #(result, eyg_state, files)
    }
  }
}
