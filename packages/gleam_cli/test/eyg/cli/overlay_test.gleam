import eyg/cli/helpers
import eyg/cli/overlay
import eyg/cli/tui/code
import gleam/list
import gleam/string
import loam/sandbox
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

fn run(session, source, state, sandbox) {
  let assert #(sandbox.Returned(code.Returned(result:, ..)), _) =
    code.run_with_policy(session, source, state, False)
    |> sandbox.run(sandbox)
  result
}

pub fn type_check_halts_run_test() {
  let input =
    source.Code(
      "{
  llm: {provider: Mistral({api_key: \"misty_secret\"}), model: \"le-chonk\"},
  policy: {}
}",
    )
  let assert #(sandbox.Returned(#(Ok(session), state)), _) =
    overlay.setup(input, helpers.config, [], [], helpers.state())
    |> sandbox.run(sandbox.sandbox())
  let code = "(_) -> { !int_add(1, \"2\") }"
  let assert Error(reason) = run(session, code, state, sandbox.sandbox())
  assert string.contains(reason, "type mismatch")
}

fn filesystem_session(record_gate, path_gate) {
  let rules = [
    #("ReadFile", policy.PolicyField("read_file")),
    #("WriteFile", policy.PolicyField("write_file")),
    #("AppendFile", policy.PolicyField("append_file")),
    #("DeleteFile", policy.PolicyField("delete_file")),
    #("MakeDirectory", policy.PolicyField("make_directory")),
    #("ReadDirectory", policy.PolicyField("read_directory")),
  ]
  let code = "let record_gate = " <> record_gate <> "
let path_gate = " <> path_gate <> "
{
  llm: {provider: Mistral({api_key: \"misty_secret\"}), model: \"le-chonk\"},
  policy: {
    read_file: record_gate, write_file: record_gate, append_file: record_gate,
    delete_file: path_gate, make_directory: path_gate, read_directory: path_gate
  }
}"
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/project/work")
    |> sandbox.with_file("/project/lib/agent.eyg", code)
  let assert #(sandbox.Returned(#(Ok(session), state)), sandbox) =
    overlay.setup(
      source.File("/project/lib/agent.eyg"),
      helpers.config,
      computer.effects() |> interface.take(list.map(rules, fn(rule) { rule.0 })),
      policy.match_rules(computer.effects(), rules),
      helpers.state(),
    )
    |> sandbox.run(sandbox)
  #(session, state, sandbox)
}

pub fn filesystem_policies_receive_absolute_paths_test() {
  let #(session, state, sandbox) =
    filesystem_session(
      "(lift) -> { Mock(Error(lift.path)) }",
      "(path) -> { Mock(Error(path)) }",
    )
  use path <- list.each([
    "./sub/../target",
    "../work/target",
    "/project/work/./target",
  ])
  let path = "\"" <> path <> "\""
  use code <- list.each([
    "perform ReadFile({path: " <> path <> ", offset: 7, limit: 11})",
    "perform WriteFile({path: "
      <> path
      <> ", contents: !string_to_binary(\"payload\")})",
    "perform AppendFile({path: "
      <> path
      <> ", contents: !string_to_binary(\"payload\")})",
    "perform DeleteFile(" <> path <> ")",
    "perform MakeDirectory(" <> path <> ")",
    "perform ReadDirectory(" <> path <> ")",
  ])
  assert run(session, code, state, sandbox)
    == Ok("Error(\"/project/work/target\")")
}

pub fn filesystem_policies_resolve_paths_from_source_test() {
  let #(session, state, sandbox) =
    filesystem_session(
      "(lift) -> { Mock(Error(lift.path)) }",
      "(path) -> { Mock(Error(path)) }",
    )
  let sandbox =
    sandbox.with_file(
      sandbox,
      "/project/lib/read.eyg",
      "(path) -> { perform ReadFile({path, offset: 0, limit: 100}) }",
    )
  let code = "let read = import \"../lib/read.eyg\"\nread(\"./sub/../target\")"
  assert run(session, code, state, sandbox)
    == Ok("Error(\"/project/lib/target\")")
}

pub fn invalid_filesystem_paths_return_an_effect_error_test() {
  let #(session, state, sandbox) =
    filesystem_session(
      "(lift) -> { Mock(Error(lift.path)) }",
      "(path) -> { Mock(Error(path)) }",
    )
  let code =
    "perform ReadFile({path: \"../../../target\", offset: 0, limit: 1})"
  assert run(session, code, state, sandbox) == Ok("Error(\"invalid path\")")
}
