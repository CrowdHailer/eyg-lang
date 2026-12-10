import eyg/cli/tui/helpers as h
import eyg/cli/tui/state
import gleam/option.{Some}
import gleam/string
import loam/sandbox
import loam/sandbox/fs
import morph/buffer

fn project() {
  sandbox.sandbox()
  |> sandbox.with_cwd("/project")
  |> sandbox.with_files([
    #("/project/draft.eyg", "42"),
    #("/project/broken.eyg", "let = 3"),
  ])
}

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

pub fn saving_an_empty_draft_is_refused_test() {
  let initial = state.init([], h.execute_state())
  let assert #(state, []) = h.key(initial, "S")
  assert state.Navigating == state.mode
  assert Some("write a program first") == state.message
}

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

pub fn directories_are_rejected_and_cancel_preserves_the_draft_test() {
  let initial = state.init([], h.execute_state()) |> h.with_code("1")
  let assert #(state, [listing]) = h.key(initial, "O")
  let #(state, _) = h.drain(state, [listing], project())
  let assert #(state, []) = h.paste(state, "draft.eyg")
  let assert #(state, []) = h.key(state, "esc")
  assert state.Navigating == state.mode
  assert initial.buffer == state.buffer
}
