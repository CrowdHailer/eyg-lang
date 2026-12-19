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
      }
      Ok(#(Chat(..chat, status:), actions))
    }
  }
}

pub fn from_llm(chat: Chat, result: Result(chat.Completion(_), _), counter) {
  case chat.status {
    Ready -> #(chat, [])
    Running(run:, follow_up:) ->
      agent.run_handle(run, agent.Thought(result), counter)
      |> after_handle(follow_up, chat.history)
  }
}

pub fn from_evaluation(chat: Chat, id: Int, result: String, counter) {
  case chat.status {
    Ready -> #(chat, [])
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
        [_, ..] -> todo
      }
    }
    agent.RunFailed(run:, reason:) -> todo
  }
}
