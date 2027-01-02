import etui/span
import etui/style
import eyg/analysis/type_/binding/debug
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/isomorphic
import eyg/cli/internal/roles
import eyg/cli/runtime
import eyg/cli/tui/state
import eyg/hub/cache
import eyg/interpreter/simple_debug
import eyg/interpreter/value
import eyg/ir/tree
import filepath
import gleam/int
import gleam/list
import gleam/option.{None}
import morph/buffer
import morph/projection
import touch_grass/role

/// The role and workspace that limit the shell and agent.
pub fn access(context: runtime.Context) {
  let role = role_span(context.role)
  case context.workspace {
    None -> [role]
    option.Some(workspace) -> [
      role,
      span.span_plain(" in " <> filepath.base_name(workspace.root)),
    ]
  }
}

fn role_span(active: option.Option(roles.Role)) {
  let colour = case active {
    None -> role.Yellow
    option.Some(role) -> role.colour
  }
  let index = case colour {
    role.Red -> 1
    role.Green -> 2
    role.Yellow -> 3
    role.Blue -> 4
    role.Magenta -> 5
    role.Cyan -> 6
  }
  span.span_styled(
    roles.name(active),
    style.default_style() |> style.with_fg(style.Indexed(index)),
  )
}

fn focus_type(state: state.State) {
  case state.buffer.projection.0 {
    projection.Exp(_) -> {
      case buffer.target_info(state.buffer) {
        Ok(info) ->
          case info.status {
            Ok(Nil) -> Ok(info.type_)
            Error(reason) -> Error(#(reason, info.type_))
          }
        Error(_) -> Ok(isomorphic.Var(-1))
      }
    }
    _ ->
      case buffer.selection_type(state.buffer) {
        Ok(type_) -> Ok(type_)
        Error(_) -> Ok(isomorphic.Var(-1))
      }
  }
}

fn split(rest, errors, loading, state) {
  case rest {
    [] -> #(list.reverse(loading), list.reverse(errors))
    [#(_, error.MissingReference(reference)) as error, ..rest] ->
      case state.reference_loading(state, reference) {
        True -> split(rest, errors, [reference, ..loading], state)
        False -> split(rest, [error, ..errors], loading, state)
      }
    [error, ..rest] -> split(rest, [error, ..errors], loading, state)
  }
}

/// Keys to get started while the draft is empty.
fn empty_status(state: state.State) -> span.Line {
  case state.mode {
    state.Navigating -> {
      let hints = case state.history {
        [] -> "/ commands · Ctrl+Q quit"
        _ -> "↑ history · / commands · Ctrl+Q quit"
      }
      span.line_new([
        span.span_styled(
          hints,
          style.default_style() |> style.add_modifier(style.dim()),
        ),
      ])
    }
    _ -> span.line_plain("")
  }
}

pub fn status(state: state.State) -> List(span.Line) {
  case state.mode {
    state.Navigating
    | state.FreeInput(..)
    | state.PickSingle(..)
    | state.PickRelease(..)
    | state.PickImport(..) ->
      case state.message, state.empty_draft(state) {
        None, True -> empty_status(state)
        None, False if state.buffer.analysis == None ->
          span.line_plain("unchecked")
        None, False -> {
          let #(loading, errors) =
            split(buffer.block_errors(state.buffer), [], [], state)

          let infer = case list.length(loading), list.length(errors) {
            0, 0 ->
              span.span_styled(
                "✔  ",
                style.default_style() |> style.with_fg(style.Indexed(2)),
              )
            0, n if n < 10 ->
              span.span_styled(
                "!" <> int.to_string(n) <> " ",
                style.default_style() |> style.with_fg(style.Indexed(1)),
              )
            0, _ ->
              span.span_styled(
                "!9+",
                style.default_style() |> style.with_fg(style.Indexed(1)),
              )
            n, _ if n < 10 ->
              span.span_styled(
                "◌" <> int.to_string(n) <> " ",
                style.default_style() |> style.with_fg(style.Indexed(3)),
              )
            _, _ ->
              span.span_styled(
                "◌9+",
                style.default_style() |> style.with_fg(style.Indexed(3)),
              )
          }
          let space = span.span_plain("· ")
          let focus = case focus_type(state) {
            Ok(isomorphic.Var(-1)) -> span.span_plain("")
            Ok(type_) -> span.span_plain(debug.mono(type_))
            Error(#(error.MissingReference(reference) as reason, _)) ->
              case state.reference_loading(state, reference) {
                True ->
                  span.span_styled(
                    "loading " <> tree.reference_to_string(reference),
                    style.default_style() |> style.with_fg(style.Indexed(3)),
                  )
                False ->
                  span.span_styled(
                    debug.reason(reason),
                    style.default_style() |> style.with_fg(style.Indexed(1)),
                  )
              }
            Error(#(error.Todo, type_)) ->
              span.span_styled(
                "needs: " <> debug.mono(type_),
                style.default_style() |> style.with_fg(style.Indexed(3)),
              )
            Error(#(reason, _)) ->
              span.span_styled(
                debug.reason(reason),
                style.default_style() |> style.with_fg(style.Indexed(1)),
              )
          }
          span.line_new([infer, space, focus])
        }
        option.Some(message), _ ->
          span.line_new([
            span.span_styled(
              "! " <> message,
              style.default_style() |> style.with_fg(style.Indexed(1)),
            ),
          ])
      }
      |> list.wrap
    state.History(selected:, ..) -> [
      span.line_new([
        span.span_styled(
          "history "
            <> int.to_string(selected + 1)
            <> "/"
            <> int.to_string(list.length(state.history))
            <> " · ↑↓ select · Enter recall · k code · K effects · Esc edit",
          style.default_style() |> style.with_fg(style.Indexed(6)),
        ),
      ]),
    ]
    state.Running(active:, env: _, k: _, occured:) -> {
      let display = case active {
        state.Handling(task_id: _, label:, lift:) ->
          label <> "(" <> simple_debug.inspect(lift) <> ")"
        state.Blocked(dep: cache.Content(cid:)) ->
          tree.reference_to_string(tree.Content(cid))
        state.Blocked(dep: cache.Pinned(release)) ->
          tree.release_to_string(release)
      }
      let last =
        span.line_new([
          span.span_styled(
            "◌ " <> display,
            style.default_style() |> style.with_fg(style.Indexed(3)),
          ),
        ])
      let previous =
        list.drop(occured, 5)
        |> list.filter(fn(effect) {
          list.contains(["StandardOut", "StandardError"], effect.0)
        })
      let recent = list.take(occured, 5)
      let effects =
        list.append(recent, previous)
        |> list.map(show_effect)
      list.reverse([last, ..effects])
    }
  }
}

pub fn show_effect(effect) {
  let #(label, #(lift, reply)) = effect
  case label, lift {
    "StandardOut", value.String(line) ->
      span.line_new([
        span.span_styled(
          "✎ " <> line,
          style.default_style() |> style.with_fg(style.Indexed(7)),
        ),
      ])
    "StandardError", value.String(line) ->
      span.line_new([
        span.span_styled(
          "! " <> line,
          style.default_style() |> style.with_fg(style.Indexed(7)),
        ),
      ])
    _, _ ->
      span.line_new([
        span.span_styled(
          "✔ " <> debug_effect(label, lift, reply),
          style.default_style() |> style.with_fg(style.Indexed(7)),
        ),
      ])
  }
}

fn debug_effect(label, lift, reply) {
  label
  <> "("
  <> simple_debug.inspect(lift)
  <> ") -> "
  <> simple_debug.inspect(reply)
}
