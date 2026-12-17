import gleam/string
import gleeunit
import lustre/element
import ogre/origin
import overlay/public/view
import overlay/session
import overlay/web/context
import overlay/web/state

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn queue_controls_test() {
  let model = state.new(state.Config(origin.https("eyg.test"), context.Default))
  let idle = view.render(model) |> element.to_string
  assert string.contains(idle, ">send<")
  let agent = session.update(model.agent, session.Prompt("hello"), 1).0
  let model =
    state.State(..model, agent:, status: state.Asking, input: "do this later")
  let #(model, _) = state.update(model, state.QueueInput(session.FollowUp))
  let busy = view.render(model) |> element.to_string
  assert string.contains(busy, ">steer<")
  assert string.contains(busy, ">follow up<")
  assert string.contains(busy, "do this later")
}
