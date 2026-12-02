//// Signing in and up, shared by every design.

import gleam/option.{None, Some}
import gleam/string
import showcase/design
import showcase/model.{type Model}
import showcase/ui.{type Frame, Primary, Quiet, Secondary, ink}

pub fn ellipsis(s: String, w: Int) -> String {
  case ui.len(s) > w {
    True -> string.slice(s, 0, w - 1) <> "…"
    False -> s
  }
}

/// Rows the form or the account takes.
pub fn auth_height(model: Model) -> Int {
  case model.user, model.mode {
    Some(_), _ -> 8
    None, model.SignIn -> 13
    None, model.SignUp -> 16
  }
}

pub fn focused(model: Model, f: model.Focus) -> Bool {
  model.focus == Some(f)
}

/// The form to sign in or up, or the signed in account, at a width.
pub fn auth(frame: Frame, x: Int, y: Int, w: Int, model: Model) -> Frame {
  let d = frame.design
  let handle = d.login == design.Handle
  case model.user {
    Some(#(email, organisation)) -> {
      let frame =
        frame
        |> ui.text(x, y, "Signed in", ink(d.ink) |> ui.bold)
        |> ui.text(x, y + 2, email, ink(d.accent) |> ui.bold)
        |> ui.text(x, y + 3, "organisation " <> organisation, ink(d.muted))
      let #(frame, bw) =
        ui.button(
          frame,
          x,
          y + 5,
          "Open boxes →",
          Primary,
          False,
          model.Go(model.Boxes),
        )
      ui.button(
        frame,
        x + bw + 2,
        y + 5,
        "Sign out",
        Secondary,
        False,
        model.SignOut,
      ).0
    }
    None -> {
      let tab = fn(frame, tx, label, mode) {
        let active = model.mode == mode
        let ink = case active {
          True -> ink(d.ink) |> ui.bold |> ui.underlined
          False -> ink(d.muted)
        }
        frame
        |> ui.text(tx, y, label, ink)
        |> ui.hot(tx, y, ui.len(label), 1, model.Auth(mode))
      }
      let frame =
        frame
        |> tab(x, "Sign in", model.SignIn)
        |> ui.text(x + 9, y, "·", ink(d.muted))
        |> tab(x + 11, "Create account", model.SignUp)
      let frame =
        ui.field(
          frame,
          x:,
          y: y + 2,
          w:,
          label: "Email",
          value: model.email,
          secret: False,
          focused: focused(model, model.Email),
          placeholder: "you@example.com",
          action: model.Focus(model.Email),
        )
      let frame =
        ui.field(
          frame,
          x:,
          y: y + 5,
          w:,
          label: "Password",
          value: model.password,
          secret: True,
          focused: focused(model, model.Password),
          placeholder: "at least 8 characters",
          action: model.Focus(model.Password),
        )
      let #(frame, next) = case model.mode {
        model.SignIn -> #(frame, y + 8)
        model.SignUp -> #(
          ui.field(
            frame,
            x:,
            y: y + 8,
            w:,
            label: case handle {
              True -> "Handle"
              False -> "Organisation"
            },
            value: model.organisation,
            secret: False,
            focused: focused(model, model.Organisation),
            placeholder: case handle {
              True -> "@ada"
              False -> "acme"
            },
            action: model.Focus(model.Organisation),
          ),
          y + 11,
        )
      }
      let #(label, other) = case model.mode {
        model.SignIn -> #("Sign in →", "New here? Create an account")
        model.SignUp -> #("Create account →", "Have an account? Sign in")
      }
      let frame =
        ui.button(
          frame,
          x,
          next + 1,
          label,
          Primary,
          focused(model, model.Submit),
          model.SubmitAuth,
        ).0
      let frame =
        ui.button(
          frame,
          x - 2,
          next + 3,
          other,
          Quiet,
          focused(model, model.Switch),
          model.Auth(case model.mode {
            model.SignIn -> model.SignUp
            model.SignUp -> model.SignIn
          }),
        ).0
      case model.problem {
        Some(problem) ->
          ui.text(
            frame,
            x,
            next + 4,
            ellipsis(problem, w),
            ink(d.accent2) |> ui.bold,
          )
        None -> frame
      }
    }
  }
}
