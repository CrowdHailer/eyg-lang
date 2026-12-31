import etui/buffer
import etui/geometry
import etui/span
import etui/style
import etui/widgets/input
import etui/widgets/paragraph
import eyg/cli/tui/connect
import gleam/option.{None, Some}
import morph/terminal/field

pub fn render(
  buf: buffer.Buffer,
  area: geometry.Rect,
  form: connect.Form,
) -> buffer.Buffer {
  let assert [token, name, feedback] =
    geometry.split_v(area, [
      geometry.Length(1),
      geometry.Length(1),
      geometry.Fill,
    ])
  let warning = case form.exists {
    True ->
      message(
        "Provider file already exists. Saving will overwrite it.",
        style.Indexed(3),
      )
    False -> span.line_plain("")
  }
  let error = case form.error {
    Some(reason) -> message(reason, style.Indexed(1))
    None -> span.line_plain("")
  }
  let action = case form.focus, form.exists {
    connect.Token, _ -> "Enter next"
    connect.Name, True -> "Enter overwrite"
    connect.Name, False -> "Enter save"
  }
  buf
  |> render_field(token, form, connect.Token)
  |> render_field(name, form, connect.Name)
  |> paragraph.render_styled(feedback, [
    warning,
    error,
    span.line_new([span.span_dim(action <> " · Tab switch field · Esc cancel")]),
    span.line_new([span.span_dim("Saving starts a new chat.")]),
  ])
}

fn message(text, colour) {
  span.line_new([span.span_plain(text) |> span.span_fg(colour)])
}

fn render_field(buf, area, form: connect.Form, kind) {
  let assert [prompt, value] =
    geometry.split_h(area, [geometry.Length(7), geometry.Fill])
  let #(label, editing) = case kind {
    connect.Token -> #("Token:", form.token)
    connect.Name -> #("Name:", form.name)
  }
  let widget = input.input_new("") |> input.with_password(kind == connect.Token)
  let buf = paragraph.render_styled(buf, prompt, [span.line_plain(label)])
  case form.focus == kind, value.size.height {
    _, 0 -> buf
    True, _ -> field.render(buf, value, widget, editing)
    False, _ -> input.render(buf, value, widget, editing)
  }
}
