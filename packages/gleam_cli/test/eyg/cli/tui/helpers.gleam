import etui/backend
import etui/buffer as etui_buffer
import etui/geometry
import etui/span
import eyg/cli/helpers
import eyg/cli/runtime
import eyg/cli/tui/app
import eyg/cli/tui/code
import eyg/cli/tui/settings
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
import loam/system
import morph/buffer
import ogre/origin

pub const user = runtime.Context("/project", None, system.Local)

pub fn init(scope, execution) {
  app.init(
    app.Shell,
    user,
    app.prepare(settings.defaults()),
    scope,
    execution,
    helpers.config.dirs,
  )
}

pub fn run(context, source, state) {
  run_check(context, code.prepare(source), state)
}

fn run_check(context, check, state) {
  let assert #(state, None, [effect]) = code.run(context, check, state)
  use step <- system.then(effect)
  case step {
    code.ImportsRead(next) -> run_check(context, next, state)
    _ -> system.Done(step)
  }
}

pub fn with_code(state, code) {
  let assert Ok(source) = block_from_string(code)
  with_source(state, source)
}

pub fn with_source(app: app.App, source) {
  let shell =
    State(
      ..app.shell,
      buffer: buffer.from_source(source)
        |> buffer.check(app.shell.inference)
        |> cache.infer_sync(app.execute_state.cache),
    )
  app.App(..app, shell:)
}

pub fn with_run(app: app.App, active, occured) {
  let shell =
    State(
      ..app.shell,
      mode: state.Running(
        active:,
        env: builtin.default([]),
        k: istate.Empty,
        occured:,
      ),
    )
  app.App(..app, shell:)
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
  app.update(state, app.Input(backend.KeyPress(key), fn(_) { 0 }))
}

pub fn paste(state, text) {
  app.update(state, app.Input(backend.Paste(text), fn(_) { 0 }))
}

pub fn status_text(state: app.App) {
  info.status(state.shell)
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
      let #(state, effects) = app.update(state, message)
      drain(state, list.append(rest, effects), sandbox)
    }
  }
}

pub fn screen_text(state: app.App, width, height) {
  view.render(state.shell, geometry.rect_new(0, 0, width, height), [])
  |> buffer_text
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
