import etui/span
import etui/style
import etui/widgets/input
import eyg/cli/tui/state
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/string
import morph/buffer
import morph/manipulation as m

/// One hotkey row of the HUD: the key, its command name, and whether the
/// command is available at the highlighted location in the current mode.
pub type Entry {
  Entry(key: String, command: String, available: Bool)
}

/// Every hotkey valid in the current mode, grounded in the dispatch tables
/// of `state.gleam` (`command_key_press`, `history_key_press`,
/// `input_key_pressed`, the combobox modes). Availability is decided at the
/// highlighted location: edit operations are applied to the current buffer
/// and navigation results inspected, exactly as the dispatcher does.
pub fn entries(state: state.State) -> List(Entry) {
  case state.mode {
    state.Navigating -> navigating(state)
    state.History(selected:, ..) -> history(state, selected)
    state.FreeInput(input: editing, kind:) -> free_input(editing, kind)
    state.PickSingle(..) | state.PickRelease(..) | state.PickImport(..) ->
      picker()
    state.Running(..) -> [
      Entry(key: "ctrl+q", command: "quit", available: True),
      Entry(key: "esc", command: "cancel run", available: True),
    ]
  }
}

/// The Navigating mode: movement, edit operations, run and the helper keys.
/// Every entry decides availability by actually attempting the buffer
/// operation (the same call the dispatcher would make), so a dimmed key is
/// one that would fail right here. Order mirrors the dispatcher's table:
/// movement first, then operations alphabetically-ish by key, then run and
/// the navigation helpers (vacant jump, run).
fn navigating(state: state.State) -> List(Entry) {
  let up = case state.history != [] && state.empty_draft(state) {
    True -> Entry(key: "up", command: "history", available: True)
    False ->
      Entry(
        key: "up",
        command: "move up",
        available: ok(buffer.up(state.buffer)),
      )
  }
  [
    Entry(key: "ctrl+q", command: "quit", available: True),
    Entry(
      key: "right",
      command: "move right",
      available: ok(buffer.next(state.buffer)),
    ),
    Entry(
      key: "left",
      command: "move left",
      available: ok(buffer.previous(state.buffer)),
    ),
    up,
    Entry(
      key: "down",
      command: "move down",
      available: ok(buffer.down(state.buffer)),
    ),
    Entry(
      key: "q",
      command: "import file",
      available: ok(buffer.insert_explicit_reference(state.buffer)),
    ),
    operation(state, "w", m.call_with()),
    operation(state, "E", m.assign_before()),
    operation(state, "e", m.assign()),
    operation(state, "R", m.create_empty_record()),
    operation(state, "r", m.create_record()),
    operation(state, "t", m.insert_tag()),
    Entry(key: "y", command: "copy", available: False),
    Entry(key: "Y", command: "paste", available: False),
    operation(state, "i", m.insert()),
    operation(state, "o", m.overwrite()),
    operation(state, "p", m.perform(state.effect_types())),
    Entry(
      key: "a",
      command: "increase selection",
      available: ok(buffer.increase(state.buffer)),
    ),
    operation(state, "s", m.insert_string()),
    operation(state, "d", m.delete()),
    operation(state, "f", m.insert_function()),
    operation(state, "g", m.select_field()),
    operation(state, "h", m.insert_handle(state.effect_types())),
    operation(state, "j", m.insert_builtin()),
    Entry(
      key: "k",
      command: "toggle",
      available: ok(buffer.toggle_open(state.buffer)),
    ),
    operation(state, "L", m.create_empty_list()),
    operation(state, "l", m.create_list()),
    operation(state, "@", m.choose_release(state.packages(state))),
    operation(state, "#", m.insert_reference()),
    operation(state, "Z", m.redo()),
    operation(state, "z", m.undo()),
    operation(state, "x", m.spread()),
    operation(state, "c", m.call_function()),
    operation(state, "C", m.call_once()),
    operation(state, "b", m.insert_binary()),
    operation(state, "n", m.insert_integer()),
    operation(state, "m", m.insert_case()),
    operation(state, "v", m.insert_variable()),
    operation(state, "<", m.insert_before()),
    operation(state, ">", m.insert_after()),
    Entry(
      key: "enter",
      command: "run",
      available: state.buffer.analysis != None,
    ),
    Entry(
      key: " ",
      command: "jump to vacant",
      available: ok(buffer.next_vacant(state.buffer)),
    ),
  ]
}

/// The History browser: walk entries, toggle the code/effects panes, edit
/// the selected entry or step back. `up` is unavailable only at the newest
/// entry; everything else always works, so the list stays short.
fn history(state: state.State, selected: Int) -> List(Entry) {
  let count = list.length(state.history)
  [
    Entry(key: "ctrl+q", command: "quit", available: True),
    Entry(key: "up", command: "older entry", available: selected < count - 1),
    Entry(key: "down", command: "newer entry", available: True),
    Entry(key: "k", command: "toggle code", available: True),
    Entry(key: "K", command: "toggle effects", available: True),
    Entry(key: "enter", command: "edit entry", available: count > 0),
    Entry(key: "esc", command: "back", available: True),
  ]
}

/// A FreeInput dialog (text, integer, cid, save path, stdin): the widget's
/// own validation gates `enter`; quit and cancel are always available.
fn free_input(editing: input.InputState, kind: state.InputKind) -> List(Entry) {
  let widget = state.input_widget(kind)
  [
    Entry(key: "ctrl+q", command: "quit", available: True),
    Entry(
      key: "enter",
      command: "submit",
      available: case input.validate(widget, editing.value) {
        Ok(_) -> True
        Error(_) -> False
      },
    ),
    Entry(key: "esc", command: "cancel", available: True),
  ]
}

/// The combobox modes (pick value, pick release, import) share the
/// same keys; typing filters the list, so every entry is always available.
fn picker() -> List(Entry) {
  [
    Entry(key: "ctrl+q", command: "quit", available: True),
    Entry(key: "up", command: "previous", available: True),
    Entry(key: "down", command: "next", available: True),
    Entry(key: "tab", command: "complete", available: True),
    Entry(key: "enter", command: "choose", available: True),
    Entry(key: "esc", command: "cancel", available: True),
  ]
}

/// Build the entry for a morph `Operation` under `key`: the command name
/// comes from the operation itself, and availability is one trial
/// `apply` on the current buffer — the operation is pure, so trying it
/// here cannot change state, it only tells us whether the dispatcher
/// would succeed.
fn operation(state: state.State, key: String, operation: m.Operation) -> Entry {
  Entry(
    key:,
    command: operation.name,
    available: case operation.apply(state.buffer) {
      Error(Nil) -> False
      Ok(_) -> True
    },
  )
}

/// `True` when a buffer navigation/edit returned `Ok`.
fn ok(result: Result(a, b)) -> Bool {
  case result {
    Ok(_) -> True
    Error(_) -> False
  }
}

/// Render the HUD as styled lines, laid out in columns that fit `width`.
pub fn lines(state: state.State, width: Int) -> List(span.Line) {
  let entries = entries(state)
  let columns = case int.divide(width, 26) {
    Ok(n) -> int.max(1, n)
    Error(Nil) -> 1
  }
  let col_width = width / columns
  rows(entries, columns, col_width)
}

/// Lay entries out row-major: `columns` entries per rendered line, filled
/// row by row, padding a short last row with empty cells so every row has
/// the same cell count.
fn rows(entries: List(Entry), columns: Int, col_width: Int) -> List(span.Line) {
  case entries {
    [] -> []
    entries -> {
      let #(group, rest) = list.split(entries, columns)
      let cells =
        list.index_map(group, fn(entry, _) { cell(entry, col_width) })
        |> list.append(
          list.repeat(Nil, int.max(0, columns - list.length(group)))
          |> list.map(fn(_) { [] }),
        )
      [span.line_new(list.flatten(cells)), ..rows(rest, columns, col_width)]
    }
  }
}

/// Render one entry within a `col_width` column: the key bold (or heavily
/// dimmed when unavailable), the command in grey (dimmer when unavailable),
/// padded with spaces to the column width. The padding is floored at zero,
/// so an over-long command simply widens its cell.
fn cell(entry: Entry, col_width: Int) -> List(span.Span) {
  // Unavailable keys are greatly dimmed: the dim modifier applies to both
  // the key and the command, not merely a different hue.
  let key_style = case entry.available {
    True -> style.default_style() |> style.add_modifier(style.bold())
    False ->
      style.default_style()
      |> style.add_modifier(style.dim())
      |> style.with_fg(style.Indexed(8))
  }
  let command_style = case entry.available {
    True -> style.default_style() |> style.with_fg(style.Indexed(8))
    False ->
      style.default_style()
      |> style.add_modifier(style.dim())
      |> style.with_fg(style.Indexed(8))
  }
  let padding =
    col_width - string.length(entry.key) - 1 - string.length(entry.command)
    |> int.max(0)
  [
    span.span_styled(entry.key, key_style),
    span.span_styled(
      " " <> entry.command <> string.repeat(" ", padding),
      command_style,
    ),
  ]
}
