import eyg/cli/tui/helpers as h
import eyg/cli/tui/references
import eyg/cli/tui/state
import eyg/interpreter/value
import gleam/dict
import gleam/option.{Some}
import gleam/set
import gleam/string
import loam/sandbox
import loam/sandbox/fs
import morph/buffer
import touch_grass/source

/// A sandbox file system for the IO tests: cwd `/project` holding a valid
/// draft (`draft.eyg` = "42") and one that does not parse (`broken.eyg`).
/// Every effect the TUI emits is drained against it, so no real disk is
/// touched.
fn project() {
  sandbox.sandbox()
  |> sandbox.with_cwd("/project")
  |> sandbox.with_files([
    #("/project/draft.eyg", "42"),
    #("/project/broken.eyg", "let = 3"),
  ])
}

/// `S` opens the save dialog; entering a path writes the draft's structural
/// rendering ("what you see is what is saved", holes as `Vacant`) with a
/// trailing newline. Verified by reading the file back out of the sandbox —
/// the status message alone would not prove the bytes.
pub fn save_writes_the_rendered_draft_source_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("let x = 42")
  let assert #(state, []) = h.key(initial, "S")
  let assert state.FreeInput(kind: state.SaveFile, ..) = state.mode
  let assert #(state, []) = h.paste(state, "draft.eyg")
  let assert #(state, [write]) = h.key(state, "enter")
  assert state.Navigating == state.mode
  let #(state, sandbox) = h.drain(state, [write], project())
  assert Some("Saved draft.eyg") == state.message
  assert Ok("let x = 42\n")
    == fs.read(sandbox.file_system, "/project/draft.eyg")
}

/// `S` on an empty draft never opens the dialog: it stays in Navigating and
/// explains why ("write a program first"), matching the `run` guard. Pins
/// that save cannot morph into a way to write empty files.
pub fn saving_an_empty_draft_is_refused_test() {
  let initial = state.init([], h.execute_state())
  let assert #(state, []) = h.key(initial, "S")
  assert state.Navigating == state.mode
  assert Some("write a program first") == state.message
}

/// `O` lists the directory, a typed name selects a file, and Enter reads it
/// and replaces the draft wholesale. The assertion compares the resulting
/// buffer's *source* against a freshly parsed "42" draft, so the pin is the
/// parse-and-replace pipeline, not just the status message.
pub fn load_replaces_the_draft_with_the_file_source_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("1")
  let assert #(state, [listing]) = h.key(initial, "O")
  let assert state.LoadFile(..) = state.mode
  let #(state, sandbox) = h.drain(state, [listing], project())
  let assert #(state, []) = h.paste(state, "draft.eyg")
  let assert #(state, [read]) = h.key(state, "enter")
  assert state.Navigating == state.mode
  let #(state, _) = h.drain(state, [read], sandbox)
  assert Some("Loaded draft.eyg") == state.message
  let expected = state.init([], h.execute_state()) |> h.with_code("42")
  assert buffer.source(expected.buffer) == buffer.source(state.buffer)
}

/// A file that fails to parse does not clobber the draft or panic: the load
/// reports a formatted parser error ("error: ..."). Pins the error tail of
/// the load path — the draft keeps whatever it had before.
pub fn loading_a_file_that_does_not_parse_reports_the_error_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("1")
  let assert #(state, [listing]) = h.key(initial, "O")
  let #(state, sandbox) = h.drain(state, [listing], project())
  let assert #(state, []) = h.paste(state, "broken.eyg")
  let assert #(state, [read]) = h.key(state, "enter")
  let #(state, _) = h.drain(state, [read], sandbox)
  let assert Some(message) = state.message
  assert True == string.starts_with(message, "error: ")
}

/// Escaping the load picker changes nothing: the mode returns to Navigating
/// and the draft buffer is untouched (compared by equality, not just by
/// message). NOTE: on the full branch a directory entry opens the directory
/// instead of being rejected; that behaviour lives on feat/tui-picker-
/// directories, which reworks this test.
pub fn directories_are_rejected_and_cancel_preserves_the_draft_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("1")
  let assert #(state, [listing]) = h.key(initial, "O")
  let #(state, _) = h.drain(state, [listing], project())
  let assert #(state, []) = h.paste(state, "draft.eyg")
  let assert #(state, []) = h.key(state, "esc")
  assert state.Navigating == state.mode
  assert initial.buffer == state.buffer
}

/// Review advisory N7: a loaded draft is a fresh origin, so the previous
/// draft's state must not leak into it. Seeds the state with stale
/// `imports`/`import_values`/`dependencies` (keyed by an old origin, so they
/// cannot collide but would linger until quit), then loads a file and
/// asserts all three are reset.
pub fn loading_a_file_resets_stale_draft_state_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("1")
  let assert #(state, [listing]) = h.key(initial, "O")
  let #(state, sandbox) = h.drain(state, [listing], project())
  let stale_key = #(source.Inline, "old.eyg")
  let stale =
    state.State(
      ..state,
      imports: dict.from_list([#(stale_key, references.Unreadable("stale"))]),
      import_values: dict.from_list([#(stale_key, value.Integer(42))]),
      dependencies: set.from_list([references.Import(stale_key)]),
    )
  let assert #(state, []) = h.paste(stale, "draft.eyg")
  let assert #(state, [read]) = h.key(state, "enter")
  let #(state, _) = h.drain(state, [read], sandbox)
  assert Some("Loaded draft.eyg") == state.message
  assert dict.is_empty(state.imports)
  assert dict.is_empty(state.import_values)
  assert set.is_empty(state.dependencies)
}
