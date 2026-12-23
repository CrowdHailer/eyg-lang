import gleam/list
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider

/// The state of a multi turn chat between agent and user.
pub type Chat {
  Chat(
    llm: provider.Llm,
    context: provider.Context,
    tool_result_limit: Int,
    history: chat.History,
    status: ChatStatus,
  )
}

/// Create a new chat with the initial llm (model and provider)
/// and context (system prompt and tools).
pub fn new(llm, context) {
  Chat(
    llm:,
    context:,
    tool_result_limit: agent.default_tool_result_limit,
    history: [],
    status: Ready,
  )
}

pub type ChatStatus {
  Ready
  Running(run: agent.Run, follow_up: List(String))
  Failed(run: agent.Run, reason: String, follow_up: List(String))
}

/// Every message so far in reverse order, including those of the current or
/// failed run. Results of running tool calls are not included until the
/// whole batch finishes.
pub fn messages(chat: Chat) -> chat.History {
  case chat.status {
    Ready -> chat.history
    Running(run:, ..) | Failed(run:, ..) -> agent.run_messages(run)
  }
}

/// Steering waiting for the results of the current tool calls.
pub fn steering(chat: Chat) -> List(String) {
  case chat.status {
    Running(run:, ..) -> run.steering
    Ready | Failed(..) -> []
  }
}

/// Follow-ups waiting for the agent to stop.
pub fn follow_ups(chat: Chat) -> List(String) {
  case chat.status {
    Running(follow_up:, ..) | Failed(follow_up:, ..) -> follow_up
    Ready -> []
  }
}

pub fn prompt(
  chat: Chat,
  message: String,
  counter,
) -> Result(#(Chat, Int, List(agent.TurnAction)), Nil) {
  case message {
    "" -> Error(Nil)
    _good_message -> {
      let #(status, counter, actions) = case chat.status {
        Ready -> {
          let #(run, counter, action) =
            agent.new_run(message, chat.history, counter)
          #(Running(run, follow_up: []), counter, [action])
        }
        Running(run:, follow_up:) -> {
          let run = agent.run_steer(run, message)
          #(Running(run:, follow_up:), counter, [])
        }
        // Continue from the turns that completed, dropping the failed turn.
        Failed(run:, reason: _, follow_up:) -> {
          let #(run, counter, action) =
            agent.new_run(message, run.prior, counter)
          #(Running(run, follow_up:), counter, [action])
        }
      }
      Ok(#(Chat(..chat, status:), counter, actions))
    }
  }
}

/// Queue a message to send when the agent would otherwise stop.
/// When the chat is ready there is nothing to wait for and it is sent at once.
pub fn follow_up(
  chat: Chat,
  message: String,
  counter: Int,
) -> Result(#(Chat, Int, List(agent.TurnAction)), Nil) {
  // TODO extract message validation
  case message, chat.status {
    "", _ -> Error(Nil)
    _, Ready | _, Failed(..) -> prompt(chat, message, counter)
    _, Running(run:, follow_up:) -> {
      let status = Running(run:, follow_up: list.append(follow_up, [message]))
      Ok(#(Chat(..chat, status:), counter, []))
    }
  }
}

/// Request the completion that failed again.
pub fn retry(chat: Chat, counter) -> #(Chat, Int, List(agent.TurnAction)) {
  case chat.status {
    Failed(run:, reason: _, follow_up:) -> {
      let #(run, counter, action) = agent.run_retry(run, counter)
      #(Chat(..chat, status: Running(run:, follow_up:)), counter, [action])
    }
    Ready | Running(..) -> #(chat, counter, [])
  }
}

/// Stop the running or failed run, the chat is ready for a new prompt.
/// Queued messages are dropped.
pub fn abort(chat: Chat) -> Chat {
  case chat.status {
    Ready -> chat
    Running(run:, ..) ->
      Chat(..chat, history: agent.run_abort(run), status: Ready)
    Failed(run:, ..) -> Chat(..chat, history: run.prior, status: Ready)
  }
}

pub fn from_llm(
  chat: Chat,
  return: #(Int, Result(chat.Completion(_), _)),
  counter,
) {
  handle(chat, agent.Thought(return.0, return.1), counter)
}

pub fn from_evaluation(chat: Chat, ref: Int, result: String, counter) {
  handle(chat, agent.Processed(ref, result), counter)
}

fn handle(chat: Chat, message, counter) {
  case chat.status {
    Ready | Failed(..) -> #(chat, counter, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, message, counter, chat.tool_result_limit)
      |> after_handle(follow_up, chat, counter)
  }
}

fn after_handle(result, follow_up, chat, counter) {
  case result {
    agent.RunContinue(run, counter, actions) -> {
      let status = Running(run:, follow_up:)
      #(Chat(..chat, status:), counter, actions)
    }
    agent.RunEnd(messages:) -> {
      // let history = list.append(messages, chat.history)
      // NOTE that a run has all messages.
      let history = messages
      case follow_up {
        [] -> #(Chat(..chat, history:, status: Ready), counter, [])
        [message, ..follow_up] -> {
          let #(run, counter, action) = agent.new_run(message, history, counter)
          #(Chat(..chat, history:, status: Running(run:, follow_up:)), counter, [
            action,
          ])
        }
      }
    }
    agent.RunFailed(run:, reason:) -> #(
      Chat(..chat, status: Failed(run:, reason:, follow_up:)),
      counter,
      [],
    )
  }
}
