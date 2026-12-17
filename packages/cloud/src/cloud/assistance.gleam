//// Assistance is a layer on top of boxes and terminals that supports natural language manipulation of an organisation
//// It is expected to support multiple interaction patterns with LLMs and other model types.
//// 
//// The Agent abstraction is a tool loop, sometimes called the inner loop.
//// A chat is a single threaded history where each new user imput is an iteration of the outer loop.
//// A ralph loop, currently not implemented, is an outer loop that works through a task list.
//// 
//// Chats are scoped to an individual box.
//// While EYG Cloud supports multiple boxes per organisation, it is encouraged for organisations to run on a mono-box setup.
//// An agents permissions within a box are specified by policies applied to the terminal calls it uses.
//// 
//// Policies are defined in files in the `/_box/config.eyg` file of the box.
//// The same is true for LLM configuration 
//// 
//// Agents are a chat that others can start, i.e. outside
//// Agent infra is also outside the box.
//// This includes setting up the providers, policies are in the box because they are part of the compute context.
//// 
//// The llm providers of an organisation are set here, a chat is with one of them by its name.

import cloud/compute/box
import cloud/storage
import cloud/storage/data/providers
import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama

/// The organisation's llm providers by name, in order of name.
pub fn providers(
  context: storage.Context,
) -> Result(List(providers.Provider), box.BoxError) {
  storage.providers(context) |> result.map_error(box.database_error)
}

/// Add an llm provider or replace the one with the same name.
/// The key for the provider's api is the organisation's secret names.
/// 
/// The caller is expected to have the api_token as a secret name
pub fn set_provider(
  context: storage.Context,
  provider: providers.Provider,
) -> Result(Nil, box.BoxError) {
  use <- bool.guard(
    provider.name == "",
    Error(box.Invalid(["A provider has a name"])),
  )

  storage.set_provider(context, provider)
  |> result.map_error(box.database_error)
  |> result.replace(Nil)
}

pub fn delete_provider(
  context: storage.Context,
  name: String,
) -> Result(Nil, box.BoxError) {
  storage.delete_provider(context, name)
  |> result.map_error(box.database_error)
  |> result.replace(Nil)
}

/// The llm with the model, from the organisation's provider with the name.
/// The provider's key is the value of the organisation's secret that it names.
pub fn llm(
  context: storage.Context,
  name: String,
  model: String,
) -> Result(provider.Llm, String) {
  use providers <- result.try(
    storage.providers(context)
    |> result.replace_error("the providers could not be read"),
  )
  use providers.Provider(provider:, ..) <- result.try(
    list.find(providers, fn(provider) { provider.name == name })
    |> result.replace_error("there is no provider " <> name),
  )
  use provider <- result.map(case provider {
    provider.Ollama(ollama.Config(api_key: None, ..)) -> Ok(provider)
    provider.Ollama(ollama.Config(origin:, api_key: Some(secret))) -> {
      use key <- result.map(secret_value(context, secret))
      provider.Ollama(ollama.Config(origin:, api_key: Some(key)))
    }
    provider.Mistral(mistral.Config(api_key: secret)) -> {
      use key <- result.map(secret_value(context, secret))
      provider.Mistral(mistral.Config(api_key: key))
    }
  })
  provider.Llm(provider:, model:)
}

fn secret_value(context, name) {
  use secrets <- result.try(
    storage.secrets(context)
    |> result.replace_error("the secrets could not be read"),
  )
  case list.key_find(secrets, name) {
    Ok(Ok(value)) -> Ok(value)
    Ok(Error(Nil)) ->
      Error("the secret " <> name <> " cannot be opened, set it again")
    Error(Nil) -> Error("there is no secret " <> name)
  }
}
