import eyg/cli/helpers
import eyg/cli/runtime
import eyg/cli/shell
import eyg/hub/cache
import eyg/interpreter/value as v
import eyg/ir/dag_json
import eyg/parser
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import loam/execute
import loam/ir
import loam/sandbox
import loam/system
import multiformats/cid/v1
import touch_grass/source

pub fn interactive_session_retains_modules_and_types_test() {
  let #(reference, sandbox) = module_server()
  let sandbox =
    with_lines(sandbox, ["let x = " <> reference, reference, "/type x", ""])
  let assert #(sandbox.Returned(Ok(0)), sandbox) =
    sandbox.run(shell.execute(None, helpers.user, state()), sandbox)
  assert sandbox.network_state == 1
  assert list.contains(sandbox.stdout, "5")
  assert list.contains(sandbox.stdout, "Integer")
  assert sandbox.stderr == []
}

pub fn interactive_session_retains_modules_after_errors_test() {
  let #(reference, sandbox) = module_server()
  let sandbox =
    with_lines(sandbox, [
      "let x = " <> reference <> " missing_variable",
      reference,
      "/type " <> reference,
      "",
    ])
  let assert #(sandbox.Returned(Ok(0)), sandbox) =
    sandbox.run(shell.execute(None, helpers.user, state()), sandbox)
  assert sandbox.network_state == 1
  assert list.contains(sandbox.stdout, "5")
  assert list.contains(sandbox.stdout, "Integer")
  let assert [error] = sandbox.stderr
  assert string.contains(error, "missing_variable")
}

pub fn interactive_session_retains_initialization_state_test() {
  list.each(["x", "perform Break({})"], fn(tail) {
    let #(reference, sandbox) = module_server()
    let input =
      source.Code(
        "{shell: (_) -> { let x = " <> reference <> " " <> tail <> " }}",
      )
    let sandbox = with_lines(sandbox, [reference, "/type " <> reference, ""])
    let assert #(sandbox.Returned(Ok(0)), sandbox) =
      sandbox.run(shell.execute(Some(input), helpers.user, state()), sandbox)
    assert sandbox.network_state == 1
    assert list.contains(sandbox.stdout, "5")
    assert list.contains(sandbox.stdout, "Integer")
    assert sandbox.stderr == []
  })
}

fn module_server() {
  let module = ir.integer(5)
  let cid = helpers.cid_from_tree(module) |> v1.to_string
  let reply = response.new(200) |> response.set_body(dag_json.to_block(module))
  let sandbox =
    sandbox.with_network(
      sandbox.sandbox(),
      fn(request, count) {
        assert request.path == "/modules/" <> cid
        #(Ok(reply), count + 1)
      },
      0,
    )
  #("#" <> cid, sandbox)
}

fn with_lines(sandbox, lines) {
  list.fold(lines, sandbox, fn(sandbox, line) {
    sandbox.with_prompt_response(sandbox, Ok(line))
  })
}

pub fn multiline_input_preserves_token_boundaries_test() {
  let sandbox =
    with_lines(sandbox.sandbox(), [
      "let identity = (n) -> { let value = n",
      "value }",
      "identity(7)",
      "9",
      "",
    ])
  let assert #(sandbox.Returned(Ok(0)), sandbox) =
    sandbox.run(shell.execute(None, helpers.user, state()), sandbox)
  assert sandbox.stderr == []
  assert list.reverse(sandbox.stdout)
    == ["type /help for shell commands", "> ", "> ", "> ", "7", "> ", "9", "> "]
}

pub fn multiline_comments_end_at_the_submitted_line_test() {
  let sandbox =
    with_lines(sandbox.sandbox(), [
      "let identity = (n) -> { // return n on the next line",
      "n }",
      "identity(3)",
      "",
    ])
  let assert #(sandbox.Returned(Ok(0)), sandbox) =
    sandbox.run(shell.execute(None, helpers.user, state()), sandbox)
  assert sandbox.stderr == []
  assert list.reverse(sandbox.stdout)
    == ["type /help for shell commands", "> ", "> ", "> ", "3", "> "]
}

pub fn type_test() {
  let assert #(sandbox.Returned(#(output, _)), _) =
    shell.handle("/type 5", [], [], helpers.user, state())
    |> sandbox.run(sandbox.sandbox())
  assert [Ok("Integer")] == output
}

pub fn import_from_repl_working_directory_test() {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/project")
    |> sandbox.with_file(
      "/project/test/fixtures/source_relative/value.eyg",
      "5",
    )
  let assert #(sandbox.Returned(#(output, _)), _) =
    shell.handle(
      "import \"./test/fixtures/source_relative/value.eyg\"",
      [],
      [],
      runtime.Context("/project", None, system.Local),
      state(),
    )
    |> sandbox.run(sandbox)
  assert [Ok("5")] == output
}

pub fn scope_test() {
  let assert #(
    sandbox.Returned(#(output, #(buffer, scope, defs, state))),
    sandbox,
  ) =
    shell.handle("let x = 1", [], [], helpers.user, state())
    |> sandbox.run(sandbox.sandbox())
  assert [] == output
  assert "" == buffer
  let assert #(sandbox.Returned(#(output, _)), _) =
    shell.handle("x", scope, defs, helpers.user, state) |> sandbox.run(sandbox)
  assert [Ok("1")] == output
}

pub fn scope_empty_test() {
  assert shell.render_scope([]) == "(no variables in scope)"
}

pub fn scope_lists_variables_oldest_first_test() {
  let scope = [#("count", v.Integer(2)), #("name", v.String("ada"))]
  assert shell.render_scope(scope) == "name = \"ada\"\ncount = 2"
}

pub fn scope_shows_a_shadowed_name_once_test() {
  let scope = [#("x", v.Integer(2)), #("x", v.Integer(1))]
  assert shell.render_scope(scope) == "x = 2"
}

pub fn type_of_requires_an_expression_test() {
  assert type_of("", []) == "usage: /type <expression>"
}

pub fn type_of_integer_test() {
  assert type_of("42", []) == "Integer"
}

pub fn type_of_string_test() {
  assert type_of("\"hi\"", []) == "String"
}

pub fn type_of_builtin_application_test() {
  assert type_of("!int_add(1, 2)", []) == "Integer"
}

pub fn type_of_uses_definitions_in_scope_test() {
  // `let x = 5` entered earlier; `/type x` should know its type.
  let assert Ok(#(#([def], _), _)) = parser.block_from_string("let x = 5")
  assert type_of("x", [def]) == "Integer"
}

pub fn type_of_reports_a_type_error_test() {
  let message = type_of("!int_add(1, \"two\")", [])
  assert string.starts_with(message, "type error:")
}

pub fn type_of_shows_performed_effects_test() {
  assert type_of("perform StandardOut(\"hi\")", []) == "{} ! <StandardOut>"
}

pub fn type_of_of_a_pure_expression_has_no_effects_test() {
  // A pure expression must not gain an effect suffix.
  assert type_of("42", []) == "Integer"
}

fn type_of(argument, defs) {
  let assert #(sandbox.Returned(message), _) =
    shell.type_of(argument, defs, helpers.user, state())
    |> sandbox.run(sandbox.sandbox())
  message
}

fn state() -> execute.State {
  execute.State(origin: helpers.config.client.origin, cache: cache.empty())
}
