import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import lustre/attribute as a
import lustre/element
import lustre/element/html as h
import lustre/event

pub fn render(
  value: String,
  placeholder: String,
  handle_input: fn(String) -> a,
  handle_submit: a,
  follow_up: Option(a),
  ignore: a,
) -> element.Element(a) {
  h.div([a.class("chat-input")], [
    render_area_input(
      value,
      placeholder,
      handle_input,
      handle_submit,
      follow_up,
      ignore,
    ),
    h.div([a.class("hstack split")], [
      h.div([], []),
      case follow_up {
        None -> button("send", handle_submit)
        Some(queue) ->
          h.div([a.class("hstack")], [
            button("follow up", queue),
            button("steer", handle_submit),
          ])
      },
    ]),
  ])
}

fn button(label, message) {
  h.button([a.class("button"), a.type_("button"), event.on_click(message)], [
    h.text(label),
  ])
}

fn render_area_input(
  value,
  placeholder,
  handle_input,
  handle_submit,
  follow_up,
  ignore,
) {
  let on_keydown =
    event.advanced("keydown", {
      use key <- decode.field("key", decode.string)
      use shift <- decode.field("shiftKey", decode.bool)

      use alt <- decode.field("altKey", decode.bool)
      case key {
        "Enter" if shift ->
          decode.success(event.handler(
            dispatch: ignore,
            prevent_default: True,
            stop_propagation: False,
          ))

        "Enter" ->
          decode.success(event.handler(
            dispatch: case alt, follow_up {
              True, Some(queue) -> queue
              _, _ -> handle_submit
            },
            prevent_default: True,
            stop_propagation: False,
          ))

        _ ->
          decode.success(event.handler(
            dispatch: ignore,
            prevent_default: False,
            stop_propagation: False,
          ))
      }
    })
  h.textarea(
    [
      a.placeholder(placeholder),
      event.on_input(handle_input),
      on_keydown,
    ],
    value,
  )
}
