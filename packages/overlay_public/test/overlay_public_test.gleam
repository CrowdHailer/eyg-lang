import gleam/string
import gleeunit
import lustre/element
import ogre/origin
import overlay/public/view
import overlay/web/context
import overlay/web/provider_setup
import overlay/web/state

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn queue_controls_test() {
  let model = state.new(state.Config(origin.https("eyg.test"), context.Default))
  let #(model, _) =
    state.update(
      model,
      state.ProviderSetupMessage(provider_setup.SessionSettingsLoaded(
        "ollama",
        "model",
        "key",
      )),
    )
  let idle = view.render(model) |> element.to_string
  assert string.contains(idle, ">send<")
  assert !string.contains(idle, ">follow up<")

  let #(model, _) = state.update(model, state.UserUpdatedInput("hello"))
  let #(model, _) = state.update(model, state.UserSubmittedPrompt)
  let #(model, _) = state.update(model, state.UserUpdatedInput("do this later"))
  let #(model, _) = state.update(model, state.UserQueuedFollowUp)
  let busy = view.render(model) |> element.to_string
  assert string.contains(busy, ">steer<")
  assert string.contains(busy, ">follow up<")
  assert string.contains(busy, "do this later")
}
