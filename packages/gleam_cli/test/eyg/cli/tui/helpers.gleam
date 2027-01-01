import etui/backend
import etui/buffer as etui_buffer
import etui/geometry
import etui/span
import eyg/cli/runtime
import eyg/cli/tui/state.{State}
import eyg/cli/tui/view
import eyg/cli/tui/view/info
import eyg/hub/cache
import eyg/interpreter/builtin
import eyg/interpreter/state as istate
import eyg/parser/lexer
import eyg/parser/parser
import eyg/parser/token
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/pair
import gleam/result
import gleam/string
import loam/execute
import loam/sandbox
import morph/buffer
import ogre/origin

pub const user = runtime.Context("/project", None)

pub fn init(scope, execution) {
  state.init(scope, execution, user)
}

pub fn update(state, event) {
  state.update(state, event, user)
}

pub fn with_code(state, code) {
  let assert Ok(source) = block_from_string(code)
  with_source(state, source)
}

pub fn with_source(state, source) {
  State(
    ..state,
    buffer: buffer.from_source(source)
      |> buffer.check(state.inference)
      |> cache.infer_sync(state.execute_state.cache),
  )
}

pub fn with_run(state, active, occured) {
  State(
    ..state,
    mode: state.Running(
      active:,
      env: builtin.default([]),
      k: istate.Empty,
      occured:,
    ),
  )
}

pub fn execute_state() {
  execute.State(origin.https("eyg.test"), cache.empty())
}

pub fn block_from_string(src) {
  src
  |> lexer.lex()
  |> token.drop_whitespace()
  |> token.drop_comments()
  |> parser.block()
  |> result.map(pair.first)
}

pub fn key(state, key) {
  update(state, state.Input(backend.KeyPress(key)))
}

pub fn paste(state, text) {
  update(state, state.Input(backend.Paste(text)))
}

pub fn status_text(state) {
  info.status(state)
  |> list.flat_map(fn(line: span.Line) { line.spans })
  |> list.map(fn(span) { span.content })
  |> string.concat
}

pub fn drain(state, effects, sandbox) {
  case effects {
    [] -> #(state, sandbox)
    [effect, ..rest] -> {
      let assert #(sandbox.Returned(message), sandbox) =
        sandbox.run(effect, sandbox)
      let #(state, effects) = update(state, state.Task(message))
      drain(state, list.append(rest, effects), sandbox)
    }
  }
}

pub fn screen_text(state, width, height) {
  view.render(state, geometry.rect_new(0, 0, width, height), []) |> buffer_text
}

/// The characters on screen, one trimmed row per line.
pub fn buffer_text(screen) {
  let geometry.Size(width, height) = etui_buffer.area(screen).size
  int.range(0, height, [], fn(rows, y) {
    let row =
      int.range(0, width, "", fn(acc, x) {
        acc
        <> etui_buffer.cell_symbol(etui_buffer.get_cell(
          screen,
          geometry.Position(x, y),
        ))
      })
    [string.trim_end(row), ..rows]
  })
  |> list.reverse
  |> string.join("\n")
}
