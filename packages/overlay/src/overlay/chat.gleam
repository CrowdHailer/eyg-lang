import gleam/list
import overlay/agent
import overlay/llm/chat

pub type Chat {
  Chat(history: chat.History, status: ChatStatus)
}

pub fn new() {
  Chat(history: [], status: Ready)
}

// add agent context
// potentially parameterised by stream or fetch for 

pub type ChatStatus {
  Ready
  Running(run: agent.Run, follow_up: List(String))
  /// The run is kept so it can be retried.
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

/// Steering waiting for the end of the current turn.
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
) -> Result(#(Chat, List(agent.RunAction)), Nil) {
  case message {
    "" -> Error(Nil)
    _good_message -> {
      let #(status, actions) = case chat.status {
        Ready -> {
          let #(run, action) = agent.new_run(message, chat.history)
          #(Running(run, follow_up: []), [action])
        }
        // Continue from the turns that completed, dropping the failed turn.
        Failed(run:, reason: _, follow_up:) -> {
          let #(run, action) = agent.new_run(message, run.prior)
          #(Running(run, follow_up:), [action])
        }
        Running(run:, follow_up:) -> {
          let run = agent.run_steer(run, message)
          #(Running(run:, follow_up:), [])
        }
      }
      Ok(#(Chat(..chat, status:), actions))
    }
  }
}

/// Queue a message to send when the agent would otherwise stop.
/// When the chat is ready there is nothing to wait for and it is sent at once.
pub fn follow_up(
  chat: Chat,
  message: String,
) -> Result(#(Chat, List(agent.RunAction)), Nil) {
  case message, chat.status {
    "", _ -> Error(Nil)
    _, Ready | _, Failed(..) -> prompt(chat, message)
    _, Running(run:, follow_up:) -> {
      let status = Running(run:, follow_up: list.append(follow_up, [message]))
      Ok(#(Chat(..chat, status:), []))
    }
  }
}

/// Request the completion that failed again.
pub fn retry(chat: Chat) -> #(Chat, List(agent.RunAction)) {
  case chat.status {
    Failed(run:, reason: _, follow_up:) -> {
      let #(run, action) = agent.run_retry(run)
      #(Chat(..chat, status: Running(run:, follow_up:)), [action])
    }
    Ready | Running(..) -> #(chat, [])
  }
}

/// Stop the running or failed run, the chat is ready for a new prompt.
/// Queued messages are dropped.
pub fn abort(chat: Chat) -> Chat {
  case chat.status {
    Ready -> chat
    Running(run:, ..) -> Chat(history: agent.run_abort(run), status: Ready)
    Failed(run:, ..) -> Chat(history: run.prior, status: Ready)
  }
}

pub fn from_llm(
  chat: Chat,
  ref: Int,
  result: Result(chat.Completion(_), String),
) {
  case chat.status {
    Ready | Failed(..) -> #(chat, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, agent.Thought(ref, result))
      |> after_handle(follow_up, chat.history)
  }
}

pub fn from_evaluation(chat: Chat, id: Int, result: String) {
  case chat.status {
    Ready | Failed(..) -> #(chat, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, agent.Processed(id, result))
      |> after_handle(follow_up, chat.history)
  }
}

fn after_handle(result, follow_up, history) {
  case result {
    agent.RunContinue(run, actions) -> {
      let status = Running(run:, follow_up:)
      #(Chat(history:, status:), actions)
    }
    agent.RunEnd(messages:) -> {
      // let history = list.append(messages, chat.history)
      // NOTE that a run has all messages.
      let history = messages
      case follow_up {
        [] -> #(Chat(history:, status: Ready), [])
        [message, ..follow_up] -> {
          let #(run, action) = agent.new_run(message, history)
          #(Chat(history:, status: Running(run:, follow_up:)), [action])
        }
      }
    }
    agent.RunFailed(run:, reason:) -> #(
      Chat(history:, status: Failed(run:, reason:, follow_up:)),
      [],
    )
  }
}
