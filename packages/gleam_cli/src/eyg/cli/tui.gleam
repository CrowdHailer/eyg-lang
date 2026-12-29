import etui/backend
import etui/buffer
import etui/geometry
import etui/input
import eyg/cli/internal/config
import eyg/cli/overlay
import eyg/cli/shell
import eyg/cli/tui/agent
import eyg/cli/tui/app
import eyg/cli/tui/policies
import eyg/cli/tui/settings
import eyg/cli/tui/state
import eyg/cli/tui/view
import eyg/cli/tui/view/agent as agent_view
import eyg/hub/cache
import gleam/bool
import gleam/io
import gleam/javascript/promise
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import javascript/mutable_reference
import loam/execute
import loam/platform/computer
import loam/system
import plinthx/browser/abort
import plinthx/node/fs
import plinthx/node/process
import plinthx/node/timers.{clear_timeout, set_timeout}
import plinthx/node/tty
import touch_grass/harness/computer as harness
import touch_grass/source

pub fn execute(
  initial_screen: app.Screen,
  input: Option(source.Input),
  config: config.Config,
) -> promise.Promise(Result(Int, String)) {
  let state = execute.State(config.client.origin, cache.ready())
  use #(scope, state) <- promise.try_await(
    system.run(shell.read_input(input, state)),
  )

  let assert Ok(global_process) = process.get()
  let stdin = tty.stdin(global_process)
  let stdout = tty.stdout(global_process)
  use <- bool.guard(
    !tty.is_read_tty(stdin) || !tty.is_write_tty(stdout),
    promise.resolve(Error("The TUI needs terminal input and output")),
  )
  let raw = tty.is_raw(stdin)

  use preferences <- promise.try_await(
    promise.resolve(settings.load(config.dirs)),
  )
  use trusted <- promise.await(case initial_screen {
    app.Shell -> promise.resolve(False)
    app.Overlay -> trust_project(stdin)
  })
  let input = case trusted {
    True -> source.File(".overlay.eyg")
    False ->
      source.Code(
        "{llm:{provider: Ollama({origin: \"http://localhost:11434\", api_key: None({})}),model:\"llama3.2\"}, policy: "
        <> policies.builtin(False)
        <> "}",
      )
  }
  use #(session, eyg_state) <- promise.await(
    system.run(overlay.setup(
      input,
      config,
      computer.effects(),
      harness.policy_spec(),
      state,
    )),
  )
  let agent = result.map(session, agent.new(_, eyg_state, preferences))
  let initial = app.init(initial_screen, agent, state.init(scope, state))
  let state =
    mutable_reference.new(case trusted {
      True -> initial
      False -> app.onboard(initial)
    })
  let input = mutable_reference.new("")
  let timeout = mutable_reference.new(None)
  let cancel_timeout = fn() {
    case mutable_reference.set(timeout, None) {
      Some(timer) -> clear_timeout(timer)
      None -> Nil
    }
  }
  let screen = geometry.rect_new(0, 0, tty.columns(stdout), tty.rows(stdout))
  let screen_ref = mutable_reference.new(screen)

  let controller = mutable_reference.new(None)
  let layout = agent_view.cache()
  let previous = mutable_reference.new(None)
  let frame = mutable_reference.new(None)
  let draw = fn() {
    let current =
      view.render_app(
        mutable_reference.get(state),
        mutable_reference.get(screen_ref),
        layout,
      )

    let output = case mutable_reference.set(previous, Some(current)) {
      Some(old) -> buffer.diff_to_ansi(old, current)
      _ -> backend.op_to_ansi(backend.ClearScreen) <> buffer.to_ansi(current)
    }
    backend.ops_to_ansi([
      backend.BeginSynchronizedOutput,
      backend.Write(output),
      backend.EndSynchronizedOutput,
    ])
    |> io.print
  }

  let finished = mutable_reference.new(False)
  let listeners = mutable_reference.new([])
  promise.new(fn(resolve) {
    let finish = fn(result) {
      case mutable_reference.set(finished, True) {
        True -> Nil
        False -> resolve(result)
      }
    }
    // A promise executor catches exceptions even when invoked by a later event.
    let guard = fn(action) {
      let _ =
        promise.new(fn(done) {
          case mutable_reference.get(finished) {
            True -> Nil
            False -> action()
          }
          done(Nil)
        })
        |> promise.rescue(fn(error) { finish(Error(string.inspect(error))) })
      Nil
    }
    let subscribe = fn(remove) {
      let _ = mutable_reference.update(listeners, fn(all) { [remove, ..all] })
      Nil
    }
    let redraw = fn(events) {
      case events, mutable_reference.get(frame) {
        [app.AgentTask(agent.Streamed(..))], None -> {
          let timer =
            set_timeout(
              fn() {
                let _ = mutable_reference.set(frame, None)
                guard(draw)
              },
              32,
            )
          let _ = mutable_reference.set(frame, Some(timer))
          Nil
        }
        [app.AgentTask(agent.Streamed(..))], Some(_) -> Nil
        _, _ -> draw()
      }
    }
    let dispatch = fn(events) {
      dispatch(events, state, redraw, finish, guard, controller)
    }
    let dispatch_input = fn(events) {
      let area = mutable_reference.get(screen_ref)
      let limit = agent_view.scroll_limit(area, layout, _)
      dispatch(list.map(events, app.Input(_, limit)))
    }
    let on_text = fn(chunk) {
      use <- guard
      cancel_timeout()
      let input.Parsed(events, remainder) =
        input.parse(mutable_reference.get(input) <> chunk)
      let _ = mutable_reference.set(input, remainder)
      // A paste ends at its closing marker, never at an inactivity timeout.
      case remainder == "" || string.starts_with(remainder, "\u{1b}[200~") {
        True -> Nil
        False -> {
          let timer =
            set_timeout(
              fn() {
                use <- guard
                let _ = mutable_reference.set(timeout, None)
                let pending = mutable_reference.set(input, "")
                dispatch_input(input.flush(pending))
              },
              40,
            )
          let _ = mutable_reference.set(timeout, Some(timer))
          Nil
        }
      }
      dispatch_input(events)
    }
    guard(fn() {
      subscribe(tty.on_end(stdin, fn() { finish(Ok(0)) }))
      subscribe(tty.on_read_error(stdin, fn(reason) { finish(Error(reason)) }))
      subscribe(
        tty.on_write_error(stdout, fn(reason) { finish(Error(reason)) }),
      )
      subscribe(
        tty.on_resize(stdout, fn(_) {
          use <- guard
          let screen =
            geometry.rect_new(0, 0, tty.columns(stdout), tty.rows(stdout))
          let _ = mutable_reference.set(screen_ref, screen)
          let _ = mutable_reference.set(previous, None)
          draw()
        }),
      )
      tty.set_raw_mode(stdin, True)
      backend.ops_to_ansi([
        backend.EnterAltScreen,
        // The TUI draws its own cursor.
        backend.Write("\u{1b}[?25l"),
        backend.EnableMouse,
        backend.EnableBracketedPaste,
      ])
      |> io.print
      subscribe(tty.on_text(stdin, on_text))
      dispatch_input([backend.Tick])
    })
  })
  |> promise.map(fn(result) {
    cancel_provider(controller)
    cancel_timeout()
    case mutable_reference.get(frame) {
      Some(timer) -> clear_timeout(timer)
      None -> Nil
    }
    list.each(mutable_reference.get(listeners), fn(remove) { remove() })
    io.print(backend.restore_sequence())
    tty.pause(stdin)
    tty.set_raw_mode(stdin, raw)
    result
  })
  |> promise.rescue(fn(error) { Error(string.inspect(error)) })
}

pub type ContinueOrStop(state, return) {
  Continue(state)
  Stop(return)
}

pub fn apply_until(
  over list: List(a),
  from initial: acc,
  with fun: fn(acc, a) -> ContinueOrStop(acc, return),
) -> ContinueOrStop(acc, return) {
  case list {
    [] -> Continue(initial)
    [first, ..rest] ->
      case fun(initial, first) {
        Continue(next_accumulator) -> apply_until(rest, next_accumulator, fun)
        Stop(b) -> Stop(b)
      }
  }
}

fn dispatch(events, state, draw, finish, guard, controller) {
  // No events no redraw needed
  use <- bool.guard(events == [], Nil)
  case
    apply_until(events, #(mutable_reference.get(state), []), fn(acc, event) {
      let #(next, effects) = app.update(acc.0, event)
      case next.quit {
        True -> Stop(0)
        False -> Continue(#(next, list.append(acc.1, effects)))
      }
    })
  {
    Stop(status) -> finish(Ok(status))
    Continue(#(next, effects)) -> {
      let old = mutable_reference.set(state, next)
      case old.agent, next.agent {
        Ok(before), Ok(after)
          if before.performing != None && after.performing == None
        -> cancel_provider(controller)
        _, _ -> Nil
      }
      draw(events)
      list.each(effects, fn(effect) {
        let _ =
          perform(effect, controller)
          |> promise.map(fn(message) {
            use <- guard
            dispatch([message], state, draw, finish, guard, controller)
          })
          |> promise.rescue(fn(error) { finish(Error(string.inspect(error))) })
        Nil
      })
    }
  }
}

fn cancel_provider(controller) {
  case mutable_reference.set(controller, None) {
    Some(active) -> abort.abort(active)
    None -> Nil
  }
}

fn perform(task, controller) {
  case task {
    system.FetchStream(req, resume) -> {
      cancel_provider(controller)
      let active = abort.create()
      let _ = mutable_reference.set(controller, Some(active))
      system.run_stream(req, resume, abort.request(active, _))
    }
    _ -> system.run(task)
  }
}

fn trust_project(stdin) {
  case fs.lstat(".overlay.eyg") {
    Error(_) -> promise.resolve(False)
    Ok(_) -> {
      let raw = tty.is_raw(stdin)
      io.print(
        "Run .overlay.eyg with full host access? [y/N]  N starts read-only. ",
      )
      tty.set_raw_mode(stdin, True)
      let listeners = mutable_reference.new([])
      promise.new(fn(resolve) {
        let text =
          tty.on_text(stdin, fn(key) { resolve(key == "y" || key == "Y") })
        let end = tty.on_end(stdin, fn() { resolve(False) })
        let err = tty.on_read_error(stdin, fn(_) { resolve(False) })
        let _ = mutable_reference.set(listeners, [text, end, err])
        Nil
      })
      |> promise.map(fn(trusted) {
        list.each(mutable_reference.get(listeners), fn(remove) { remove() })
        tty.set_raw_mode(stdin, raw)
        io.println("")
        trusted
      })
    }
  }
}
