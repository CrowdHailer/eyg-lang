import eyg/cli/args.{user}
import eyg/cli/tui/app
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import touch_grass/source

fn parse(argv) {
  let assert args.Launch(args.Discover, None, command) = args.parse(argv)
  command
}

pub fn run_test() {
  let file = "example.eyg.json"
  assert args.Run(source.File(file), user) == parse(["run", file])
}

pub fn run_code_test() {
  let code = "!print(\"hello\")"
  assert args.Run(source.Code(code), user) == parse(["run", "-c", code])
}

pub fn run_code_long_flag_test() {
  let code = "!print(\"hello\")"
  assert args.Run(source.Code(code), user) == parse(["run", "--code", code])
}

pub fn run_stdin_test() {
  assert args.Run(source.Stdin, user) == parse(["run", "-"])
}

pub fn run_stdin_long_flag_test() {
  assert args.Run(source.Stdin, user) == parse(["run", "--stdin"])
}

pub fn eval_code_test() {
  let code = "!int_add(1, 1)"
  assert args.Eval(source.Code(code)) == parse(["eval", "-c", code])
}

pub fn eval_stdin_test() {
  assert args.Eval(source.Stdin) == parse(["eval", "-"])
}

pub fn eval_stdin_long_flag_test() {
  assert args.Eval(source.Stdin) == parse(["eval", "--stdin"])
}

pub fn check_stdin_test() {
  assert args.Check(source.Stdin) == parse(["check", "-"])
}

pub fn check_stdin_long_flag_test() {
  assert args.Check(source.Stdin) == parse(["check", "--stdin"])
}

pub fn compile_code_test() {
  let code = "!int_add(1, 1)"
  assert args.Compile(source.Code(code)) == parse(["compile", "-c", code])
}

pub fn compile_stdin_test() {
  assert args.Compile(source.Stdin) == parse(["compile", "-"])
}

pub fn compile_stdin_long_flag_test() {
  assert args.Compile(source.Stdin) == parse(["compile", "--stdin"])
}

pub fn script_from_cid_test() {
  let cid = "#baguqeerat6kjk2gjedpjcv4tuh5qiozijzgbhenep5cjfbe7vgc2ehjcqlma"
  assert args.Script(source.Code(cid), [], user) == parse([cid])
}

pub fn script_from_cid_with_args_test() {
  let cid = "#baguqeerat6kjk2gjedpjcv4tuh5qiozijzgbhenep5cjfbe7vgc2ehjcqlma"
  assert args.Script(source.Code(cid), ["a", "b"], user)
    == parse([cid, "a", "b"])
}

pub fn script_from_package_test() {
  assert args.Script(source.Code("@standard"), [], user) == parse(["@standard"])
}

pub fn script_code_with_args_test() {
  assert parse(["script", "-c", "{}", "a", "-"])
    == args.Script(source.Code("{}"), ["a", "-"], user)
}

const reader = args.Named("reader")

pub fn role_precedes_the_program_test() {
  assert parse([]) == args.Shell(None, user)
  assert parse(["shell", "--role", "reader"]) == args.Shell(None, reader)
  assert parse(["shell", "--role", "reader", "entry.eyg"])
    == args.Shell(Some(source.File("entry.eyg")), reader)
  assert parse(["run", "--role", "reader", "-c", "1"])
    == args.Run(source.Code("1"), reader)
  assert parse(["script", "--role", "reader", "-", "--role", "user"])
    == args.Script(source.Stdin, ["--role", "user"], reader)
}

pub fn initial_tui_and_chat_role_test() {
  assert parse(["tui"]) == args.Tui(app.Shell, None, user)
  assert parse(["chat"]) == args.Tui(app.Chat, None, user)
  assert parse(["chat", "--role", "reader"]) == args.Tui(app.Chat, None, reader)
  assert parse(["tui", "--role", "reader"]) == args.Tui(app.Shell, None, reader)
  assert parse(["tui", "--role", "reader", "entry.eyg"])
    == args.Tui(app.Shell, Some(source.File("entry.eyg")), reader)
  assert parse(["tui", "--role", "reader", "-c", "{}"])
    == args.Tui(app.Shell, Some(source.Code("{}")), reader)
}

pub fn a_command_with_the_wrong_arguments_is_not_a_script_test() {
  use arguments <- list.each([
    ["run"],
    ["run", "--role", "reader"],
    ["run", "a.eyg", "b.eyg"],
    ["shell", "a.eyg", "b.eyg"],
    ["shell", "--role"],
    ["script"],
    ["script", "--role", "reader", "--role", "user", "app.eyg"],
    ["script", "--policy", "p.eyg", "--policy", "q.eyg", "app.eyg"],
    ["script", "--role", "user", "--policy", "p.eyg", "app.eyg"],
    ["script", "--policy", "p.eyg", "--role", "user", "app.eyg"],
    ["shell", "--policy"],
    ["run", "--policy", "", "app.eyg"],
    ["tui", "--policy", "-c", "{}"],
    ["chat", "a.eyg"],
    ["chat", "--role"],
    ["chat", "--role", "reader", "a.eyg"],
    ["tui", "--role"],
    ["tui", "--role", "-c", "{}"],
    ["tui", "--role", "reader", "--role", "user"],
    ["fetch"],
    ["publish", "a"],
  ])
  let assert args.InvalidArguments(message) = parse(arguments)
  let assert [command, ..] = arguments
  assert string.starts_with(message, "usage: eyg " <> command)
}

pub fn signatory_inspection_commands_test() {
  assert parse(["signatory", "list"]) == args.SignatoryList
  assert parse(["signatory", "show", "personal"])
    == args.SignatoryShow("personal")
  assert string.contains(args.help_text, "signatory list")
  assert string.contains(args.help_text, "signatory show <name>")
}

pub fn malformed_signatory_commands_are_not_scripts_test() {
  let assert args.InvalidArguments(message) = parse(["signatory", "show"])
  assert string.starts_with(message, "usage: eyg signatory initial <name>")
  assert parse(["script", "signatory", "list"])
    == args.Script(source.File("signatory"), ["list"], user)
}

pub fn workspace_options_test() {
  assert args.parse(["--workspace", "here"])
    == args.Launch(args.Workspace("here"), None, args.Shell(None, user))
  assert args.parse([
      "--workspace",
      "here",
      "run",
      "--role",
      "reader",
      "-c",
      "1",
    ])
    == args.Launch(
      args.Workspace("here"),
      None,
      args.Run(source.Code("1"), reader),
    )
  assert args.parse(["tui", "--policy", "p", "--workspace", "here"])
    == args.Launch(
      args.Workspace("here"),
      None,
      args.Tui(app.Shell, None, args.PolicyFile("p")),
    )
  assert args.parse([
      "script",
      "--workspace",
      "outer",
      "entry.eyg",
      "--workspace",
      "inner",
    ])
    == args.Launch(
      args.Workspace("outer"),
      None,
      args.Script(source.File("entry.eyg"), ["--workspace", "inner"], user),
    )
  assert args.parse(["--env-file", "vars", "tui", "--workspace", "here"])
    == args.Launch(
      args.Workspace("here"),
      Some("vars"),
      args.Tui(app.Shell, None, user),
    )
  assert args.parse(["--env-file", "vars"])
    == args.Launch(args.Discover, Some("vars"), args.Shell(None, user))
  assert args.parse(["run", "--escape", "-"])
    == args.Launch(args.Escape, None, args.Run(source.Stdin, user))
  assert parse(["script", "entry.eyg", "--escape"])
    == args.Script(source.File("entry.eyg"), ["--escape"], user)
  use argv <- list.each([
    ["--escape", "--escape"],
    ["--workspace", ".", "--escape"],
    ["--escape", "--workspace", "."],
    ["--env-file", "vars", "--escape"],
    ["--escape", "--env-file", "vars"],
    ["--workspace", "here", "--env-file", "a", "--env-file", "b"],
    ["--workspace"],
    ["--workspace=here"],
    ["script", "--workspce", ".", "entry.eyg"],
    ["run", "--workspace", "-c", "1"],
    ["--workspace", "outer", "eval", "--workspace", "inner", "-"],
    ["--workspace", ".", "eval", "--role", "reader", "-"],
  ])
  let assert args.InvalidArguments(_) = args.parse(argv).command
  Nil
}
