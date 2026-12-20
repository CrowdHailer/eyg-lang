import cloud/assistance
import cloud/compute
import cloud/helpers
import cloud/storage/data/providers
import gleam/option.{None}
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/mistral
import overlay/llm/provider/ollama

pub fn llm_of_a_provider_test() {
  let context = helpers.context()
  let assert Ok(local) = origin.from_string("http://localhost:11434")
  let local = provider.Ollama(ollama.Config(local, None))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("local", local))
  assert Ok(provider.Llm(local, "qwen"))
    == assistance.llm(context, "local", "qwen")
  // The key is the value of the secret that the provider names.
  let keyed = provider.Mistral(mistral.Config("MISTRAL_KEY"))
  let assert Ok(Nil) =
    assistance.set_provider(context, providers.Provider("mistral", keyed))
  assert Error("there is no secret MISTRAL_KEY")
    == assistance.llm(context, "mistral", "small")
  let assert Ok(Nil) = compute.set_secret(context, "MISTRAL_KEY", "key")
  assert Ok(provider.Llm(provider.Mistral(mistral.Config("key")), "small"))
    == assistance.llm(context, "mistral", "small")
  assert Error("there is no provider other")
    == assistance.llm(context, "other", "small")
}
