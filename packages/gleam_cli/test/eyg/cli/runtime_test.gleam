import eyg/cli/helpers
import eyg/cli/runtime
import eyg/cli/tui/code
import eyg/cli/tui/helpers as h
import eyg/interpreter/evaluation
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/sandbox
import loam/system
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/role
import touch_grass/source

fn run(context, source, state, sandbox) {
  let assert #(sandbox.Returned(code.Returned(result:)), _) =
    h.run(context, source, state)
    |> sandbox.run(sandbox)
  result
}

pub fn type_check_halts_run_test() {
  let context = runtime.Context("/", None, system.Local)
  let code = "(_) -> { !int_add(1, \"2\") }"
  let assert Error(reason) =
    run(context, code, helpers.state(), sandbox.sandbox())
  assert string.contains(reason, "type mismatch")
}

fn filesystem_context(record_gate, path_gate) {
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
  read_file: record_gate, write_file: record_gate, append_file: record_gate,
  delete_file: path_gate, make_directory: path_gate, read_directory: path_gate
}"
  let cwd = "/project/work"
  let assert evaluation.Done(Ok(gates)) =
    policy.prepare(
      code,
      source.Host("/project/lib/agent.eyg"),
      policy.match_rules(computer.effects(), rules),
    )
  let context =
    runtime.Context(
      cwd,
      Some(role.Role("files", role.Green, gates)),
      system.Local,
    )
  #(context, helpers.state(), sandbox.with_cwd(sandbox.sandbox(), cwd))
}

pub fn filesystem_policies_receive_absolute_paths_test() {
  let #(context, state, sandbox) =
    filesystem_context(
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
  assert run(context, code, state, sandbox)
    == Ok("Error(\"/project/work/target\")")
}

pub fn filesystem_policies_resolve_paths_from_source_test() {
  let #(context, state, sandbox) =
    filesystem_context(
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
  assert run(context, code, state, sandbox)
    == Ok("Error(\"/project/lib/target\")")
}

pub fn invalid_filesystem_paths_return_an_effect_error_test() {
  let #(context, state, sandbox) =
    filesystem_context(
      "(lift) -> { Mock(Error(lift.path)) }",
      "(path) -> { Mock(Error(path)) }",
    )
  let code =
    "perform ReadFile({path: \"../../../target\", offset: 0, limit: 1})"
  assert run(context, code, state, sandbox) == Ok("Error(\"invalid path\")")
}
