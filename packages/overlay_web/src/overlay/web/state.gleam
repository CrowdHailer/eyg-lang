import eyg/hub/cache
import eyg/interpreter/state as istate
import eyg/parser/parser as _
import gleam/http/response.{Response}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/set
import gleam/string
import midas/continuation
import ogre/origin
import overlay/agent
import overlay/langfuse
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/llm/tool
import overlay/session as loop
import overlay/web/context
import overlay/web/provider_setup
import overlay/web/tools
import pal/system
import touch_grass/harness/browser as harness

pub type Config {
  Config(origin: origin.Origin, context: context.Source)
}

// The system prompt and tools are not part of the state as they are built from readme and always one tool
pub type State {
  State(
    llm: provider.Llm,
    provider_setup: provider_setup.State,
    context_source: context.Source,
    context: context.Status,
    status: AgentStatus,
    agent: loop.Session,
    input: String,
    input_error: Option(String),
    origin: origin.Origin,
    cache: cache.Cache(tools.Meta),
    counter: Int,
    expanded: set.Set(Int),
  )
}

pub type AgentStatus {
  Waiting
  Asking
  Streaming(reader: system.Reader, remaining: BitArray)
  Executing(calls: tools.Calls)
}

pub fn new(config: Config) -> State {
  let Config(origin:, context:) = config
  let llm =
    provider.Llm(
      provider: provider.Ollama(ollama.Config(origin:, api_key: None)),
      model: "",
    )
  let cache = cache.ready()
  let #(status, cache) = context.load(context, cache)
  State(
    llm:,
    provider_setup: provider_setup.new(),
    context_source: context,
    context: status,
    status: Waiting,
    agent: loop.new(),
    input: "",
    input_error: None,
    origin: origin,
    cache:,
    counter: 0,
    expanded: set.new(),
  )
}

pub fn init(config) {
  let state = new(config)
  let #(_, provider_effects) = provider_setup.init()
  let #(state, effects) = flush(state)
  let provider_effects =
    list.map(provider_effects, system.map(_, ProviderSetupMessage))
  #(state, list.append(provider_effects, effects))
}

pub type Effect(t) {
  Browser(system.Effect(Message))
  Done(t)
}

fn flush(state: State) {
  let State(cache:, ..) = state
  let #(cache, effects) = cache.flush(cache)
  let effects =
    list.map(effects, fn(effect) {
      {
        use message <- continuation.then(cache.compute(
          effect,
          state.origin,
          system.fetch,
          system.hash,
        ))
        continuation.return(CacheMessage(message))
      }(system.Done)
    })
  #(State(..state, cache:), effects)
}

pub type Message {
  ProviderSetupMessage(provider_setup.Message)
  UserUpdatedInput(String)
  UserSubmittedPrompt
  QueueInput(loop.Queue)
  LlmStartedStreaming(reader: system.Reader)
  LlmStreamedCompletion(
    completions: List(chat.Completion(tool.Call)),
    remaining: BitArray,
  )
  LlmStreamFinished(Result(Nil, String))
  UserClickedExpand(Int)
  UserClickedShrink(Int)
  // run messages
  EffectHandled(task_id: Int, value: istate.Value(tools.Meta))
  CacheMessage(cache.ActionCompleted)
  Ignore
}

pub fn update(
  state: State,
  message: Message,
) -> #(State, List(system.Effect(Message))) {
  case message {
    ProviderSetupMessage(message) -> {
      let can_save = case state.status {
        Waiting -> True
        _ -> False
      }
      let #(setup, actions, llm) =
        provider_setup.update(
          state.provider_setup,
          message,
          state.origin,
          can_save,
        )
      let state = State(..state, provider_setup: setup)
      let state = case llm {
        Some(llm) -> State(..state, llm:)
        None -> state
      }
      let actions = list.map(actions, system.map(_, ProviderSetupMessage))
      #(state, actions)
    }
    UserUpdatedInput(input) -> {
      let state = State(..state, input:)
      #(state, [])
    }
    QueueInput(queue) ->
      case loop.state(state.agent), string.trim(state.input) {
        loop.Idle, _ | _, "" -> #(state, [])
        loop.Running(_), text -> {
          let #(agent, _) =
            loop.update(state.agent, loop.Enqueue(queue, text), langfuse.now())
          #(State(..state, agent:, input: "", input_error: None), [])
        }
      }
    UserSubmittedPrompt ->
      case
        state.provider_setup.configured,
        state.status,
        context.loading(state.context)
      {
        False, _, _ -> {
          let provider_setup =
            provider_setup.require_configuration(state.provider_setup)
          #(State(..state, provider_setup:), [])
        }
        // The readme is part of the system prompt, so a session cannot start
        // before the context it is for has arrived.
        True, Waiting, True -> {
          let state =
            State(..state, input_error: Some("Context is still loading"))
          #(state, [])
        }
        True, Waiting, False -> {
          case string.trim(state.input) {
            "" -> #(State(..state, input_error: Some("")), [])
            input -> {
              advance(
                State(..state, input: "", input_error: None),
                loop.Prompt(input),
              )
            }
          }
        }
        True, _, _ -> {
          let state =
            State(..state, input_error: Some("Cant send another message"))
          #(state, [])
        }
      }
    LlmStartedStreaming(reader) ->
      case state.status {
        Asking -> #(State(..state, status: Streaming(reader, <<>>)), [
          stream_next_chunk(state.llm.provider, reader, <<>>),
        ])
        _ -> #(state, [])
      }
    LlmStreamedCompletion(new, remaining) ->
      case state.status, loop.state(state.agent) {
        Streaming(reader, _), loop.Running(run) -> {
          let agent =
            list.fold(new, state.agent, fn(agent, chunk) {
              loop.update(agent, loop.Chunk(run.turn.id, chunk), langfuse.now()).0
            })
          #(State(..state, agent:, status: Streaming(reader, remaining)), [
            stream_next_chunk(state.llm.provider, reader, remaining),
          ])
        }
        _, _ -> #(state, [])
      }
    LlmStreamFinished(result) ->
      case state.status, loop.state(state.agent), result {
        Streaming(..),
          loop.Running(loop.Run(_, loop.Turn(id, loop.Generating(partial)))),
          Ok(Nil)
        -> advance(state, loop.Completed(id, Ok(partial)))
        Asking, loop.Running(run), Error(reason)
        | Streaming(..), loop.Running(run), Error(reason)
        ->
          advance(
            State(..state, input_error: Some(reason)),
            loop.Completed(run.turn.id, Error(reason)),
          )
        _, _, _ -> #(state, [])
      }
    UserClickedExpand(index) -> {
      let expanded = set.insert(state.expanded, index)
      #(State(..state, expanded:), [])
    }
    UserClickedShrink(index) -> {
      let expanded = set.delete(state.expanded, index)
      #(State(..state, expanded:), [])
    }
    EffectHandled(task_id:, value:) -> {
      case state.status {
        // executing is always a non empty list
        Executing(calls) -> {
          current_context(state)
          |> tools.effect_handled(calls, task_id, value)
          |> run_effects_if_any_remain_to_do(state)
        }
        _ -> #(state, [])
      }
    }
    CacheMessage(message) -> {
      let #(cache, _done) = cache.update(state.cache, message, fn(_) { [] })
      let previous = state.cache.cursor_status
      let was_pulling =
        previous == cache.Pulling || previous == cache.ReadyToPull
      let not_pulling =
        cache.cursor_status != cache.Pulling
        && cache.cursor_status != cache.ReadyToPull
      let stopped_pulling = was_pulling && not_pulling

      let #(context, cache) = case stopped_pulling {
        True -> context.pulled(state.context, cache)
        False -> #(state.context, cache)
      }
      let context = context.check_fetching(context, cache)

      let state = State(..state, cache:, context:)
      case state.status {
        Executing(calls) -> {
          let ctx = current_context(state)

          let #(ctx, calls) = case stopped_pulling {
            True -> list.map_fold(calls, ctx, tools.pulled)
            False -> #(ctx, calls)
          }
          list.map_fold(calls, ctx, tools.check_fetching)
          |> run_effects_if_any_remain_to_do(state)
        }
        _ -> flush(state)
      }
    }

    Ignore -> #(state, [])
  }
}

pub fn can_save_provider(state: State) {
  case state.provider_setup.restoring, state.status {
    False, Waiting -> True
    _, _ -> False
  }
}

// cache state doesn't update during the eval but needs to resume later if everything fetched at the beginning

fn current_context(state: State) {
  let State(cache:, counter:, context:, ..) = state
  tools.Context(cache:, counter:, effects: [], context: context.module(context))
}

/// If a stream message is completed, and effect is handled or a cache message received then resolve calls sees what stage tool calls are in.
/// 
fn run_effects_if_any_remain_to_do(return, state: State) {
  let #(ctx, calls) = return

  let tools.Context(cache:, counter:, effects: inner, context: _) = ctx
  let effects =
    list.map(
      inner,
      system.map(_, fn(return) {
        let #(id, value) = return
        EffectHandled(task_id: id, value:)
      }),
    )

  let state = State(..state, cache:, counter:)
  let #(state, cache_effects) = flush(state)
  let effects = list.append(cache_effects, effects)

  case tools.all_returns(calls), loop.state(state.agent) {
    Ok([chat.ToolResultMessage(_, text, images)]),
      loop.Running(loop.Run(_, loop.Turn(_, loop.Executing(id, _, _))))
    -> {
      let #(state, next) =
        advance(state, loop.Returned(id, tool.Return(text, images)))
      #(state, list.append(effects, next))
    }
    _, _ -> #(State(..state, status: Executing(calls)), effects)
  }
}

fn advance(state: State, message) {
  let #(agent, action) = loop.update(state.agent, message, langfuse.now())
  let state = State(..state, agent:)
  case action {
    None -> #(State(..state, status: Waiting), [])
    Some(loop.Fetch(_)) -> #(State(..state, status: Asking), [
      fetch_completion(state),
    ])
    Some(loop.Execute(_, call)) ->
      current_context(state)
      |> tools.execute_all([call])
      |> run_effects_if_any_remain_to_do(state)
  }
}

fn fetch_completion(state) {
  use response <- system.FetchStreamResponse(completion_request(state))

  case response {
    Ok(Response(200, body:, ..)) -> LlmStartedStreaming(body)
    Ok(Response(status: 401, body: _, ..)) ->
      LlmStreamFinished(Error("Provider rejected the API token (401)."))
    Ok(Response(status:, body: _, ..)) ->
      LlmStreamFinished(Error(
        "Provider returned HTTP " <> int.to_string(status) <> ".",
      ))
    Error(reason) -> LlmStreamFinished(Error(string.inspect(reason)))
  }
  |> system.Done
}

fn stream_next_chunk(provider, reader, remaining) {
  use chunk <- system.ReadChunk(reader)
  case chunk {
    Ok(Some(chunk)) -> {
      let #(completions, remaining) =
        provider.completion_chunk_parse(provider, remaining, chunk)
      LlmStreamedCompletion(completions, remaining)
    }
    Ok(None) -> LlmStreamFinished(Ok(Nil))
    Error(reason) -> LlmStreamFinished(Error(string.inspect(reason)))
  }
  |> system.Done
}

fn completion_request(state: State) {
  let context =
    provider.Context(
      system_prompt: agent.system_prompt(
        state.origin,
        harness.effects(),
        context.readme(state.context),
      ),
      tools: agent.tools(),
    )
  let history = loop.history(state.agent)
  provider.stream_completion_request(state.llm, context, history)
}
