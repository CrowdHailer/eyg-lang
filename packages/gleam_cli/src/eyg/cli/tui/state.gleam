import etui/backend
import etui/style
import etui/widgets/input
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/runtime
import eyg/cli/tui/files
import eyg/cli/tui/references
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/state as istate
import eyg/interpreter/value
import eyg/ir/tree as ir
import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/set
import gleam/string
import loam/execute
import loam/platform/computer
import loam/system
import morph/analysis
import morph/buffer.{type Buffer}
import morph/command
import morph/editable as e
import morph/manipulation as m
import morph/picker
import morph/projection
import morph/repl/history
import morph/terminal
import morph/terminal/combobox
import morph/terminal/field
import multiformats/cid/v1
import touch_grass/abort
import touch_grass/harness/computer as harness
import touch_grass/policy
import touch_grass/source
import touch_grass/standard_in

/// Note the buffer is a morph buffer not an etui buffer
pub type State {
  State(
    quit: Bool,
    mode: Mode,
    buffer: Buffer,
    scope: istate.Scope(source.Location),
    inference: infer.Context,
    history: List(history.Entry(source.Location)),
    loading: set.Set(ir.Reference),
    message: Option(String),
    counter: Int,
    imports: dict.Dict(references.FileKey, references.File),
    import_values: dict.Dict(references.FileKey, execute.Value),
    dependencies: set.Set(references.Dependency),
  )
}

pub type Mode {
  Navigating
  FreeInput(input: input.InputState, kind: InputKind)
  PickSingle(box: combobox.Combobox, rebuild: m.Rebuild(String))
  PickRelease(box: combobox.Combobox, rebuild: m.Rebuild(ir.Release))
  PickImport(
    box: combobox.Combobox,
    rebuild: m.Rebuild(ir.Reference),
    listed: String,
    entries: List(files.Entry),
  )
  // Browsing history, newest first. Expanded entries collapse on leaving.
  History(selected: Int, code: set.Set(Int), effects: set.Set(Int))
  Running(
    active: Active,
    env: istate.Env(source.Location),
    k: istate.Stack(source.Location),
    occured: List(history.EffectRecord(source.Location)),
  )
  // id is likely to be added in when we get a full IDE
  // ReadingFromClipboard(id: String, rebuild: Rebuild(e.Expression))
  // Running(id: String, run: Run)
  // UnFocused
}

/// Same as repl.Run(meta) except when finished it always moves to history.
pub type Active {
  Handling(task_id: Int, label: String, lift: execute.Value)
  Blocked(dep: cache.Dependency)
}

pub type InputKind {
  // PickSingle(m.Rebuild(String))
  PickCid(m.Rebuild(v1.Cid))
  // PickRelease(m.Rebuild(ir.Release))
  EnterText(m.Rebuild(String))
  EnterInteger(m.Rebuild(Int))
  ReplyStandardIn(
    // active: Active,
    env: istate.Env(source.Location),
    k: istate.Stack(source.Location),
    occured: List(history.EffectRecord(source.Location)),
  )
}

pub type Event {
  Input(backend.InputEvent)
  Task(Message)
  ContextChanged
  CacheChanged
}

pub type Message {
  GateDecided(
    Int,
    source.Location,
    policy.Action(source.Location, harness.Effect),
  )
  EffectHandled(task_id: Int, value: istate.Value(source.Location))
  DirectoryListed(directory: String, entries: List(files.Entry))
  ImportRead(
    task_id: Int,
    key: references.FileKey,
    result: Result(ir.Node(source.Location), String),
  )
}

/// Use the same configuration for rendering and editing the input.
pub fn input_widget(kind: InputKind) -> input.InputWidget {
  case kind {
    EnterText(_) -> input.input_new("Enter text")
    EnterInteger(_) ->
      input.input_new("Enter an integer")
      |> input.with_validator(fn(value) {
        case int.parse(value) {
          Ok(_) -> Ok(Nil)
          Error(_) -> Error("Enter a valid integer")
        }
      })
    ReplyStandardIn(..) -> input.input_new("Standard input")
    PickCid(_) ->
      input.input_new("Enter a content reference")
      |> input.with_validator(fn(value) {
        case parse_content_reference(value) {
          Ok(_) -> Ok(Nil)
          Error(_) -> Error("Enter a valid cid")
        }
      })
  }
  |> input.with_error_color(style.Indexed(1))
}

fn parse_content_reference(value: String) {
  let cid = case value {
    "#" <> cid -> cid
    cid -> cid
  }
  v1.from_string(cid)
}

pub fn init(
  scope: istate.Scope(source.Location),
  execute_state: execute.State,
  context: runtime.Context,
) -> State {
  let inference = repl_context(scope, context)
  let buffer =
    buffer.empty()
    |> buffer.check(inference)
    |> cache.infer_sync(execute_state.cache)

  State(
    quit: False,
    mode: Navigating,
    buffer:,
    scope:,
    inference:,
    history: [],
    loading: set.new(),
    message: None,
    counter: 0,
    imports: dict.new(),
    import_values: dict.new(),
    dependencies: set.new(),
  )
}

pub fn repl_context(
  scope: List(#(String, istate.Value(source.Location))),
  context: runtime.Context,
) -> infer.Context {
  analysis.repl_context(scope, source.Location(source.Inline, source.Json))
  |> infer.with_effects(runtime.effect_types(context))
}

pub fn update(
  state: State,
  event: Event,
  context: runtime.Context,
  execution: execute.State,
) -> #(State, execute.State, List(system.Effect(Message))) {
  let #(next, effects) = transition(state, event, #(context, execution))
  let next = case next.scope == state.scope && event != ContextChanged {
    True -> next
    False -> State(..next, inference: repl_context(next.scope, context))
  }
  let retry = case event {
    Input(_) -> True
    Task(_) | ContextChanged | CacheChanged -> False
  }
  case next.buffer.analysis {
    Some(_) -> #(next, execution, effects)
    None -> {
      let #(next, execution, reads) = check_buffer(next, execution, retry)
      #(next, execution, list.append(effects, reads))
    }
  }
}

fn transition(
  state: State,
  event: Event,
  context: #(runtime.Context, execute.State),
) {
  // A message stays until the next input from the user.
  let state = case event {
    Input(_) -> State(..state, message: None)
    Task(_) | ContextChanged | CacheChanged -> state
  }
  case state.mode, event {
    _, ContextChanged -> {
      let next = case context.0.host {
        system.Local ->
          State(..state, buffer: buffer.invalidate(state.buffer), message: None)
        system.Workspace(..) -> {
          // Don't carry bindings, cached imports or pending reads across roles.
          let fresh = init([], context.1, context.0)
          State(..fresh, counter: state.counter)
        }
      }
      #(next, [])
    }
    _, Input(backend.KeyPress("ctrl+q")) -> #(State(..state, quit: True), [])
    _, CacheChanged -> cache_updated(state, context.1.cache)
    _, Task(ImportRead(id, key, result)) ->
      case dict.get(state.imports, key) {
        Ok(references.Reading(current)) if current == id -> {
          let file = case result {
            Ok(module) -> references.Read(module, False)
            Error(reason) -> references.Unreadable(reason)
          }
          #(
            State(
              ..state,
              imports: dict.insert(state.imports, key, file),
              buffer: buffer.invalidate(state.buffer),
            ),
            [],
          )
        }
        _ -> #(state, [])
      }
    Running(active: _, env: _, k: _, occured:), Input(backend.KeyPress("esc"))
    ->
      history.Aborted("Cancelled")
      |> finish_run(state.scope, occured, state)
    Running(..), Input(_) -> #(state, [])
    Running(Handling(task_id:, label:, lift:), env, k, occured),
      Task(GateDecided(id, location, action))
      if id == task_id
    -> decided(action, label, lift, location, env, k, state, occured, context)
    Running(Handling(task_id:, label:, lift:), env, k, occured),
      Task(EffectHandled(id, value))
      if id == task_id
    -> resume(value, label, lift, env, k, state, occured, context)
    PickImport(box, rebuild, listed, entries), Input(event) ->
      case combobox.update(event, box) {
        combobox.Cancelled -> #(State(..state, mode: Navigating), [])
        combobox.Selected(path) -> #(import_file(state, rebuild, path), [])
        combobox.Updated(box) -> {
          let directory = files.directory(box.input.value)
          case directory == listed {
            True -> {
              let items = files.choices(listed, box.input.value, entries)
              let box = combobox.Combobox(..box, items:)
              #(
                State(..state, mode: PickImport(box, rebuild, listed, entries)),
                [],
              )
            }
            False -> {
              let box = combobox.Combobox(..box, items: [])
              #(State(..state, mode: PickImport(box, rebuild, directory, [])), [
                list_directory(directory),
              ])
            }
          }
        }
      }
    PickImport(box, rebuild, listed, _),
      Task(DirectoryListed(directory, entries))
      if directory == listed
    -> {
      let items = files.choices(listed, box.input.value, entries)
      let box = combobox.Combobox(..box, items:)
      #(State(..state, mode: PickImport(box, rebuild, listed, entries)), [])
    }
    Navigating, Input(backend.KeyPress(key:)) ->
      command_key_press(state, key, context)
    History(selected:, code:, effects:), Input(backend.KeyPress(key:)) -> #(
      history_key_press(state, selected, code, effects, key),
      [],
    )
    History(..), Input(_) -> #(state, [])
    PickSingle(box, rebuild), Input(event) ->
      case combobox.update(event, box) {
        combobox.Cancelled -> #(State(..state, mode: Navigating), [])
        combobox.Selected(value) ->
          submit_input(state, value, EnterText(rebuild), context)
        combobox.Updated(box) -> #(
          State(..state, mode: PickSingle(box, rebuild)),
          [],
        )
      }
    PickRelease(box, rebuild), Input(event) ->
      case combobox.update(event, box) {
        combobox.Cancelled -> #(State(..state, mode: Navigating), [])
        combobox.Updated(box) -> #(
          State(..state, mode: PickRelease(box, rebuild)),
          [],
        )
        combobox.Selected(name) ->
          case cache.package(context.1.cache, name) {
            Ok(cache.Entry(version:, module:, ..)) -> #(
              State(
                ..state,
                mode: Navigating,
                buffer: rebuild(ir.Release(name, version, module)),
              ),
              [],
            )
            Error(_) -> #(fail(state, "Choose a published package"), [])
          }
      }
    FreeInput(input:, kind:), Input(backend.KeyPress(key:)) ->
      input_key_pressed(state, input, kind, key, context)
    FreeInput(input:, kind:), Input(backend.Paste(text:)) -> {
      let edited = field.paste(input_widget(kind), input, text)
      #(State(..state, mode: FreeInput(edited, kind)), [])
    }
    _, Input(backend.Resize(width: _, height: _)) -> #(state, [])
    _, Input(backend.Tick) -> #(state, [])
    _, Input(backend.MousePress(x: _, y: _, button: _)) -> #(state, [])
    _, Input(backend.MouseRelease(x: _, y: _, button: _)) -> #(state, [])
    _, Input(backend.MouseScroll(x: _, y: _, up: _)) -> #(state, [])
    _, Input(backend.MouseDrag(x: _, y: _, button: _)) -> #(state, [])
    _, Input(backend.MouseMove(x: _, y: _)) -> #(state, [])
    Navigating, Input(backend.Paste(text:)) -> #(paste(state, text), [])
    _, Task(_) -> {
      #(state, [])
    }
  }
}

fn input_key_pressed(
  state: State,
  input: input.InputState,
  kind: InputKind,
  key: String,
  context: #(runtime.Context, execute.State),
) -> #(State, _) {
  case key, kind {
    "esc", ReplyStandardIn(env:, k:, occured:) -> {
      let reply = standard_in.encode(Error("Cancelled"))
      resume(reply, "StandardIn", value.unit(), env, k, state, occured, context)
    }
    "esc", _ -> #(State(..state, mode: Navigating), [])
    "enter", _ -> submit_input(state, input.value, kind, context)
    _, _ -> {
      let edited = field.edit(input_widget(kind), input, key)
      #(State(..state, mode: FreeInput(edited, kind)), [])
    }
  }
}

fn submit_input(
  state: State,
  value: String,
  kind: InputKind,
  context: #(runtime.Context, execute.State),
) -> #(State, List(_)) {
  case kind {
    EnterText(rebuild) -> #(
      State(..state, mode: Navigating, buffer: rebuild(value)),
      [],
    )
    EnterInteger(rebuild) ->
      case int.parse(value) {
        Ok(value) -> #(
          State(..state, mode: Navigating, buffer: rebuild(value)),
          [],
        )
        Error(_) -> #(state, [])
      }
    PickCid(rebuild) ->
      case parse_content_reference(value) {
        Ok(#(cid, _)) -> #(
          State(..state, mode: Navigating, buffer: rebuild(cid)),
          [],
        )
        Error(_) -> #(state, [])
      }

    ReplyStandardIn(env:, k:, occured:) -> {
      let reply = standard_in.encode(Ok(bit_array.from_string(value)))
      resume(reply, "StandardIn", value.unit(), env, k, state, occured, context)
    }
  }
}

fn command_key_press(
  state: State,
  key: String,
  context: #(runtime.Context, execute.State),
) -> #(State, List(system.Effect(Message))) {
  case key {
    "esc" -> #(state, [])
    "up" ->
      case state.history != [] && empty_draft(state) {
        True -> #(State(..state, mode: History(0, set.new(), set.new())), [])
        False -> bound(state, key, context)
      }
    "q" -> import_input(state)
    "y" -> #(fail(state, "Copy is not supported"), [])
    "Y" -> #(
      fail(state, "Use your terminal's native paste shortcut to paste"),
      [],
    )
    "enter" -> confirm(state, context)
    _ -> bound(state, key, context)
  }
}

// Keys that edit and navigate code the same way in every terminal interface.
fn bound(
  state: State,
  key: String,
  context: #(runtime.Context, execute.State),
) {
  let #(context, execution) = context
  let effects = runtime.effect_types(context)
  case terminal.binding(key, effects, packages(execution.cache)) {
    Ok(terminal.Move(name, move)) -> navigate(state, name, move)
    Ok(terminal.Edit(operation)) -> edit(state, operation)
    Error(Nil) -> #(
      fail(state, command.fail_message(command.NoKeyBinding(key))),
      [],
    )
  }
}

fn navigate(state: State, name, func) {
  case func(state.buffer) {
    Ok(buffer) -> #(State(..state, buffer:), [])
    Error(_) -> #(
      fail(state, command.fail_message(command.ActionFailed(name))),
      [],
    )
  }
}

fn edit(state: State, operation: m.Operation) -> #(State, List(_)) {
  let m.Operation(name:, apply:) = operation
  let state = case apply(state.buffer) {
    Ok(m.Resolved(buffer)) -> State(..state, buffer:)
    Ok(m.UserInput(m.EnterText(value, rebuild))) ->
      State(
        ..state,
        mode: FreeInput(input.state_from_string(value), EnterText(rebuild)),
      )
    Ok(m.UserInput(m.EnterInteger(value, rebuild))) -> {
      let value = case value {
        0 -> ""
        n -> int.to_string(n)
      }
      let mode =
        FreeInput(input.state_from_string(value), EnterInteger(rebuild))
      State(..state, mode:)
    }
    Ok(m.UserInput(m.PickSingle(picker.Typing(value, choices), rebuild))) ->
      State(
        ..state,
        mode: PickSingle(
          combobox.Combobox(
            ..combobox.new(choices),
            input: input.state_from_string(value),
            validate: fn(value) {
              case value {
                "" -> Error("Name cannot be empty")
                _ -> Ok(Nil)
              }
            },
          ),
          rebuild,
        ),
      )

    Ok(m.UserInput(m.PickRelease(picker.Typing(value, choices), rebuild))) ->
      State(
        ..state,
        mode: PickRelease(
          combobox.Combobox(
            ..combobox.new(choices),
            input: input.state_from_string(value),
          ),
          rebuild,
        ),
      )

    Ok(m.UserInput(m.PickCid(_, rebuild))) ->
      State(..state, mode: FreeInput(input.state_new(), PickCid(rebuild)))
    Ok(m.UserInput(_)) ->
      fail(state, command.fail_message(command.ActionFailed(name)))
    Error(Nil) -> fail(state, command.fail_message(command.ActionFailed(name)))
  }
  #(state, [])
}

fn confirm(state: State, context) -> #(State, List(system.Effect(Message))) {
  case state.buffer.analysis {
    None -> #(fail(state, "Program has not been checked"), [])
    Some(analysis) ->
      confirm_checked(state, infer.missing_references(analysis), context)
  }
}

fn confirm_checked(state: State, missing, context) {
  case missing {
    [] ->
      case buffer.block_errors(state.buffer) {
        [] -> run(state, context)
        _ -> #(fail(state, "Resolve type errors before running"), [])
      }
    _ -> {
      let message = case list.any(missing, reference_loading(state, _)) {
        True -> "References are still loading"
        False -> "Resolve missing references before running"
      }
      #(fail(state, message), [])
    }
  }
}

fn run(state: State, context) -> #(State, List(system.Effect(Message))) {
  let expression = projection.rebuild(state.buffer.projection)
  case expression {
    e.Vacant -> #(fail(state, "write a program"), [])
    _ -> {
      let source =
        e.to_annotated(expression, [])
        |> ir.map_annotation(fn(_) {
          source.Location(source.Inline, source.Json)
        })

      loop(block.execute(source, state.scope), state, [], context)
    }
  }
}

fn loop(
  return: Result(
    #(Option(istate.Value(source.Location)), istate.Scope(source.Location)),
    istate.Debug(source.Location),
  ),
  state: State,
  occured: List(history.EffectRecord(source.Location)),
  context: #(runtime.Context, execute.State),
) -> #(State, List(system.Effect(Message))) {
  let return =
    references.static_loop(
      return,
      context.1.cache,
      state.import_values,
      block.resume,
    )
  case return {
    Ok(#(value, scope)) ->
      finish_run(history.Success(value), scope, occured, state)
    Error(#(break.UnhandledEffect("Abort", lift), location, env, k)) ->
      case abort.decode(lift) {
        Ok(message) ->
          history.Aborted(message)
          |> finish_run(state.scope, occured, state)
        Error(reason) ->
          history.Exception(#(reason, location, env, k))
          |> finish_run(state.scope, occured, state)
      }
    Error(#(break.UnhandledEffect(label, lift), meta, env, k)) ->
      case runtime.decide(context.0, label, lift, meta, context.1) {
        system.Done(action) ->
          decided(action, label, lift, meta, env, k, state, occured, context)
        pending -> {
          let task = system.map(pending, GateDecided(state.counter, meta, _))
          suspend(task, label, lift, env, k, state, occured)
        }
      }
    Error(debug) ->
      history.Exception(debug)
      |> finish_run(state.scope, occured, state)
  }
}

/// Nothing has been written in the draft yet.
pub fn empty_draft(state: State) {
  projection.rebuild(state.buffer.projection) == e.Vacant
}

/// Up and down select entries; moving past the newest returns to editing.
fn history_key_press(state: State, selected, code, effects, key) {
  let toggle = fn(open) {
    case set.contains(open, selected) {
      True -> set.delete(open, selected)
      False -> set.insert(open, selected)
    }
  }
  case key {
    "up" -> {
      let selected = int.min(selected + 1, list.length(state.history) - 1)
      State(..state, mode: History(selected, code, effects))
    }
    "down" if selected == 0 -> State(..state, mode: Navigating)
    "down" -> State(..state, mode: History(selected - 1, code, effects))
    "esc" -> State(..state, mode: Navigating)
    "k" -> State(..state, mode: History(selected, toggle(code), effects))
    "K" -> State(..state, mode: History(selected, code, toggle(effects)))
    "enter" ->
      case list.drop(state.history, selected) {
        [] -> State(..state, mode: Navigating)
        [entry, ..] ->
          State(
            ..state,
            mode: Navigating,
            buffer: buffer.invalidate(entry.buffer),
          )
      }
    _ -> state
  }
}

/// Choose an import relative to the working directory.
fn import_input(state: State) {
  case buffer.insert_explicit_reference(state.buffer) {
    Error(_) -> #(fail(state, "Select an expression to import into"), [])
    Ok(rebuild) -> {
      let mode = PickImport(combobox.new([]), rebuild, "", [])
      #(State(..state, mode:), [list_directory("")])
    }
  }
}

fn list_directory(directory) {
  files.list(directory) |> system.map(DirectoryListed(directory, _))
}

fn import_file(state: State, rebuild, path) {
  let path = string.trim(path)
  case path == "" || string.ends_with(path, "/") {
    True -> fail(state, "Choose a file to import")
    False -> {
      let buffer = rebuild(ir.Relative(path))
      State(..state, mode: Navigating, buffer:)
    }
  }
}

fn packages(cache: cache.Cache(_)) {
  cache.packages
  |> dict.to_list
  |> list.map(fn(entry) { #(entry.0, entry.1.version) })
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
}

fn check_buffer(state: State, execution: execute.State, retry) {
  let #(buffer, tracked) =
    buffer.check(state.buffer, state.inference)
    |> references.check(
      execution.cache,
      state.imports,
      state.counter,
      state.dependencies,
      retry,
    )
  let reads =
    list.map(tracked.reads, fn(read) {
      let #(key, id) = read
      references.read(key) |> system.map(ImportRead(id, key, _))
    })
  let assert Some(analysis) = buffer.analysis
  let loading =
    infer.missing_references(analysis)
    |> list.filter(references.loading(tracked.files, tracked.cache, _))
    |> set.from_list
  #(
    State(
      ..state,
      buffer:,
      loading:,
      imports: tracked.files,
      import_values: dict.merge(state.import_values, tracked.values),
      counter: tracked.counter,
      dependencies: tracked.dependencies,
    ),
    execute.State(..execution, cache: tracked.cache),
    reads,
  )
}

pub fn reference_loading(state: State, reference) {
  set.contains(state.loading, reference)
}

fn cache_updated(state: State, cache) {
  let state = State(..state, buffer: buffer.invalidate(state.buffer))

  case state.mode {
    PickRelease(box, rebuild) -> {
      let items =
        list.map(packages(cache), fn(entry) {
          #(entry.0, int.to_string(entry.1))
        })
      #(
        State(
          ..state,
          mode: PickRelease(combobox.Combobox(..box, items:), rebuild),
        ),
        [],
      )
    }
    _ -> #(state, [])
  }
}

fn decided(action, label, lift, meta, env, k, state: State, occured, context) {
  case action {
    policy.Perform(interface, input) ->
      case interface.decode(input) {
        Ok(effect) -> {
          let source.Location(origin:, ..) = meta
          perform(effect, origin, label, lift, env, k, state, occured, context)
        }
        Error(reason) ->
          history.Exception(#(reason, meta, env, k))
          |> finish_run(state.scope, occured, state)
      }
    policy.Resume(value) ->
      loop(block.resume(value, env, k), state, occured, context)
    policy.Failed(debug) ->
      history.Exception(debug) |> finish_run(state.scope, occured, state)
    policy.Unavailable ->
      history.Exception(#(break.UnhandledEffect(label, lift), meta, env, k))
      |> finish_run(state.scope, occured, state)
  }
}

// Display approved output, but never log credentials added to a request by a gate.
fn perform(effect, origin, label, lift, env, k, state, occured, context) {
  case effect {
    harness.StandardOut(text) | harness.StandardError(text) -> {
      let output = value.String(text)
      resume(value.unit(), label, output, env, k, state, occured, context)
    }
    harness.StandardIn -> {
      let mode = FreeInput(input.state_new(), ReplyStandardIn(env, k, occured))
      #(State(..state, mode:), [])
    }
    harness.Exit(status) ->
      history.Aborted("Exited with status " <> int.to_string(status))
      |> finish_run(state.scope, occured, state)
    _ ->
      case computer.extrinsic(effect, origin) {
        system.Done(value) ->
          resume(value, label, lift, env, k, state, occured, context)
        pending -> {
          let task = system.map(pending, EffectHandled(state.counter, _))
          suspend(task, label, lift, env, k, state, occured)
        }
      }
  }
}

fn resume(value, label, lift, env, k, state, occured, context) {
  let occured = [#(label, #(lift, value)), ..occured]
  loop(block.resume(value, env, k), state, occured, context)
}

fn suspend(task, label, lift, env, k, state: State, occured) {
  let active = Handling(state.counter, label, lift)
  #(
    State(
      ..state,
      mode: Running(active, env, k, occured),
      counter: state.counter + 1,
    ),
    [task],
  )
}

fn finish_run(outcome, scope, occured, state: State) {
  let entry = history.Entry(outcome:, effects: occured, buffer: state.buffer)
  let history = [entry, ..state.history]
  let buffer = buffer.empty()
  #(
    State(
      ..state,
      mode: Navigating,
      history:,
      scope:,
      buffer:,
      imports: dict.new(),
    ),
    [],
  )
}

fn fail(state, message) {
  State(..state, message: Some(message))
}

pub fn paste(state: State, text: String) -> State {
  case buffer.set_expression(state.buffer), source.parse(text, source.Inline) {
    Ok(rebuild), Ok(source) -> {
      let expression = e.from_annotated(source) |> e.open_all
      State(..state, buffer: rebuild(expression))
    }

    Error(Nil), _ -> fail(state, "Select an expression to paste into")
    _, Error(reason) -> fail(state, reason)
  }
}
