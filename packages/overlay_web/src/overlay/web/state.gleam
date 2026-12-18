import eyg/hub/cache
import eyg/interpreter/state as istate
import eyg/parser/parser as _
import gleam/http/response.{Response}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import midas/continuation
import ogre/origin
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/llm/tool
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
    chat: chat.Chat,
    input: String,
    input_error: Option(String),
    origin: origin.Origin,
    cache: cache.Cache(tools.Meta),
    counter: Int,
    expanded: set.Set(Int),
  )
}

/// The requests the browser is performing for the chat.
/// A streamed completion is passed to the chat once it is complete.
pub type AgentStatus {
  Waiting
  Asking(ref: Int)
  Streaming(
    ref: Int,
    reader: system.Reader,
    completion: llm.Completion(tool.Call),
    remaining: BitArray,
  )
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
    chat: chat.new(),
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
  LlmStartedStreaming(reader: system.Reader)
  LlmStreamedCompletion(
    completions: List(llm.Completion(tool.Call)),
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
          case chat.prompt(state.chat, string.trim(state.input)) {
            Error(Nil) -> #(State(..state, input_error: Some("")), [])
            Ok(#(conversation, actions)) ->
              State(..state, chat: conversation, input: "", input_error: None)
              |> perform(actions)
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
        Asking(ref) -> {
          let status = Streaming(ref, reader, llm.fresh(), <<>>)
          let action = stream_next_chunk(state.llm.provider, reader, <<>>)
          #(State(..state, status:), [action])
        }
        _ -> #(state, [])
      }
    LlmStreamedCompletion(new, remaining) ->
      case state.status {
        Streaming(ref:, reader:, completion:, remaining: _) -> {
          let completion = llm.append_chunks(completion, new)
          let status = Streaming(ref:, reader:, completion:, remaining:)
          let action = stream_next_chunk(state.llm.provider, reader, remaining)
          #(State(..state, status:), [action])
        }
        _ -> #(state, [])
      }
    LlmStreamFinished(Ok(Nil)) ->
      case state.status {
        Streaming(ref:, completion:, ..) -> {
          let #(conversation, actions) =
            chat.from_llm(state.chat, ref, Ok(completion))
          perform(State(..state, chat: conversation), actions)
        }
        _ -> #(state, [])
      }
    LlmStreamFinished(Error(reason)) ->
      case state.status {
        Asking(ref:) | Streaming(ref:, ..) -> {
          let #(conversation, actions) =
            chat.from_llm(state.chat, ref, Error(reason))
          State(..state, chat: conversation, input_error: Some(reason))
          |> perform(actions)
        }
        _ -> #(state, [])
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

/// Start the requests for the chat's actions.
/// The chat requests either one completion or a batch of tool calls.
fn perform(state: State, actions) -> #(State, List(system.Effect(Message))) {
  case actions {
    [] ->
      case state.chat.status {
        chat.Running(..) -> #(state, [])
        chat.Ready | chat.Failed(..) -> #(State(..state, status: Waiting), [])
      }
    [agent.CompleteAfter(ref:, thread:), ..] -> #(
      State(..state, status: Asking(ref)),
      [fetch_completion(state, thread)],
    )
    [agent.ExecuteCode(..), ..] -> {
      let code =
        list.filter_map(actions, fn(action) {
          case action {
            agent.ExecuteCode(ref:, source:) -> Ok(#(ref, source))
            agent.CompleteAfter(..) -> Error(Nil)
          }
        })
      current_context(state)
      |> tools.execute_all(code)
      |> run_effects_if_any_remain_to_do(state)
    }
  }
}

/// After tool calls progress, start their effects and return every finished
/// call to the chat.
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

  let #(finished, running) =
    list.partition(calls, fn(call) { result.is_ok(tools.result(call)) })
  let state = State(..state, status: Executing(running))
  list.fold(finished, #(state, effects), fn(acc, call) {
    let #(state, effects) = acc
    let assert Ok(text) = tools.result(call)
    let #(conversation, actions) =
      chat.from_evaluation(state.chat, call.ref, text)
    let #(state, more) = perform(State(..state, chat: conversation), actions)
    #(state, list.append(effects, more))
  })
}

fn fetch_completion(state, thread) {
  use response <- system.FetchStreamResponse(completion_request(state, thread))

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

fn completion_request(state: State, thread: llm.History) {
  let context =
    provider.Context(
      system_prompt: agent.system_prompt(
        state.origin,
        harness.effects(),
        context.readme(state.context),
      ),
      tools: agent.tools(),
    )
  provider.stream_completion_request(state.llm, context, thread)
}
