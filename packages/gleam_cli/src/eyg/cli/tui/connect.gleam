//// Credentials are entered separately from the command picker and chat draft.

import etui/backend
import etui/text
import etui/widgets/input
import eyg/cli/internal/providers
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import morph/terminal/field

pub type Form {
  Form(
    preset: providers.Preset,
    focus: Field,
    token: input.InputState,
    name: input.InputState,
    exists: Bool,
    error: Option(String),
  )
}

pub type Field {
  Token
  Name
}

pub type Action {
  Updated(Form)
  Saved(String)
  Cancelled
}

pub fn new(directory: String, typed: String) -> Result(Form, Nil) {
  use preset <- result.try(
    list.find(providers.presets, fn(preset) {
      typed != "" && string.starts_with(preset.id, string.lowercase(typed))
    }),
  )
  Ok(Form(
    preset:,
    focus: Token,
    token: input.state_new(),
    name: input.state_from_string(preset.id),
    exists: providers.exists(directory, preset.id),
    error: None,
  ))
}

pub fn update(
  form: Form,
  directory: String,
  event: backend.InputEvent,
) -> Action {
  let editing = case form.focus {
    Token -> form.token
    Name -> form.name
  }
  let widget = input.input_new("") |> input.with_max_length(4096)
  case event {
    backend.KeyPress("esc") -> Cancelled
    backend.KeyPress("tab")
    | backend.KeyPress("backtab")
    | backend.KeyPress("up")
    | backend.KeyPress("down") -> {
      let focus = case form.focus {
        Token -> Name
        Name -> Token
      }
      Updated(Form(..form, focus:, error: None))
    }
    backend.KeyPress("enter") -> submit(form, directory)
    backend.KeyPress(key) ->
      edit(form, directory, field.edit(widget, editing, key))
    backend.Paste(content) -> {
      let content = string.trim(content)
      let control =
        list.any(string.to_utf_codepoints(content), fn(cp) {
          let n = string.utf_codepoint_to_int(cp)
          n < 32 || n == 127
        })
      // Don't silently save a truncated credential.
      let width = text.cell_width(editing.value) + text.cell_width(content)
      case control, width > widget.max_length {
        True, _ -> Updated(Form(..form, error: Some("Paste a single line.")))
        _, True -> Updated(Form(..form, error: Some("Paste is too long.")))
        False, False ->
          edit(form, directory, field.paste(widget, editing, content))
      }
    }
    _ -> Updated(form)
  }
}

fn edit(form: Form, directory, edited: input.InputState) {
  case form.focus {
    Token -> Updated(Form(..form, token: edited, error: None))
    Name -> {
      let exists = case edited.value == form.name.value {
        True -> form.exists
        False -> providers.exists(directory, edited.value)
      }
      Updated(Form(..form, name: edited, exists:, error: None))
    }
  }
}

fn submit(form: Form, directory) {
  let token = string.trim(form.token.value)
  let name = form.name.value
  case providers.validate_token(token), form.focus {
    Error(message), _ ->
      Updated(Form(..form, focus: Token, error: Some(message)))
    Ok(Nil), Token -> Updated(Form(..form, focus: Name, error: None))
    Ok(Nil), Name ->
      case
        providers.save(
          directory,
          form.preset,
          name,
          token,
          overwrite: form.exists,
        )
      {
        Ok(Nil) -> Saved(name)
        Error(message) ->
          Updated(
            Form(
              ..form,
              exists: providers.exists(directory, name),
              error: Some(message),
            ),
          )
      }
  }
}
