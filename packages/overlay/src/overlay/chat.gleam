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
  Failed(run: agent.Run, reason: String, follow_up: List(String))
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
        Running(run:, follow_up:) -> {
          let run = agent.run_steer(run, message)
          #(Running(run:, follow_up:), [])
        }
        // Continue from the turns that completed, dropping the failed turn.
        Failed(run:, reason: _, follow_up:) -> {
          let #(run, action) = agent.new_run(message, run.prior)
          #(Running(run, follow_up:), [action])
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
  // TODO extract message validation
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

pub fn from_llm(chat: Chat, result: Result(chat.Completion(_), _), counter) {
  case chat.status {
    Ready | Failed(..) -> #(chat, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, agent.Thought(result), counter)
      |> after_handle(follow_up, chat.history)
  }
}

pub fn from_evaluation(chat: Chat, id: Int, result: String, counter) {
  case chat.status {
    Ready | Failed(..) -> #(chat, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, agent.Processed(id, result), counter)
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
