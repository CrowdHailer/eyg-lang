import eyg/cli/args.{user}
import eyg/cli/tui/app
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import touch_grass/source

pub fn run_test() {
  let file = "example.eyg.json"
  assert args.Run(source.File(file), user) == args.parse(["run", file])
}

pub fn run_code_test() {
  let code = "!print(\"hello\")"
  assert args.Run(source.Code(code), user) == args.parse(["run", "-c", code])
}

pub fn run_code_long_flag_test() {
  let code = "!print(\"hello\")"
  assert args.Run(source.Code(code), user)
    == args.parse(["run", "--code", code])
}

pub fn run_stdin_test() {
  assert args.Run(source.Stdin, user) == args.parse(["run", "-"])
}

pub fn run_stdin_long_flag_test() {
  assert args.Run(source.Stdin, user) == args.parse(["run", "--stdin"])
}

pub fn eval_code_test() {
  let code = "!int_add(1, 1)"
  assert args.Eval(source.Code(code)) == args.parse(["eval", "-c", code])
}

pub fn eval_stdin_test() {
  assert args.Eval(source.Stdin) == args.parse(["eval", "-"])
}

pub fn eval_stdin_long_flag_test() {
  assert args.Eval(source.Stdin) == args.parse(["eval", "--stdin"])
}

pub fn check_stdin_test() {
  assert args.Check(source.Stdin) == args.parse(["check", "-"])
}

pub fn check_stdin_long_flag_test() {
  assert args.Check(source.Stdin) == args.parse(["check", "--stdin"])
}

pub fn compile_code_test() {
  let code = "!int_add(1, 1)"
  assert args.Compile(source.Code(code)) == args.parse(["compile", "-c", code])
}

pub fn compile_stdin_test() {
  assert args.Compile(source.Stdin) == args.parse(["compile", "-"])
}

pub fn compile_stdin_long_flag_test() {
  assert args.Compile(source.Stdin) == args.parse(["compile", "--stdin"])
}

pub fn script_from_cid_test() {
  let cid = "#baguqeerat6kjk2gjedpjcv4tuh5qiozijzgbhenep5cjfbe7vgc2ehjcqlma"
  assert args.Script(source.Code(cid), [], user) == args.parse([cid])
}

pub fn script_from_cid_with_args_test() {
  let cid = "#baguqeerat6kjk2gjedpjcv4tuh5qiozijzgbhenep5cjfbe7vgc2ehjcqlma"
  assert args.Script(source.Code(cid), ["a", "b"], user)
    == args.parse([cid, "a", "b"])
}

pub fn script_from_package_test() {
  assert args.Script(source.Code("@standard"), [], user)
    == args.parse(["@standard"])
}

pub fn script_code_with_args_test() {
  assert args.parse(["script", "-c", "{}", "a", "-"])
    == args.Script(source.Code("{}"), ["a", "-"], user)
}

const reader = args.Options(..user, role: Some(args.Named("reader")))

pub fn role_precedes_the_program_test() {
  assert args.parse([]) == args.Shell(None, user)
  assert args.parse(["shell", "--role", "reader"]) == args.Shell(None, reader)
  assert args.parse(["shell", "--role", "reader", "entry.eyg"])
    == args.Shell(Some(source.File("entry.eyg")), reader)
  assert args.parse(["run", "--role", "reader", "-c", "1"])
    == args.Run(source.Code("1"), reader)
  assert args.parse(["script", "--role", "reader", "-", "--role", "user"])
    == args.Script(source.Stdin, ["--role", "user"], reader)
}

pub fn workspace_can_be_combined_with_a_role_or_policy_test() {
  let options = fn(role) {
    args.Options(..user, place: args.Workspace("project"), role:)
  }
  assert args.parse(["tui", "--workspace", "project"])
    == args.Tui(app.Shell, None, options(None))
  assert args.parse(["chat", "--workspace", "project", "--role", "reader"])
    == args.Tui(app.Chat, None, options(Some(args.Named("reader"))))
  assert args.parse(["run", "--policy", "p.eyg", "--workspace", "project", "-"])
    == args.Run(source.Stdin, options(Some(args.PolicyFile("p.eyg"))))
  assert args.parse([
      "script",
      "--workspace",
      "project",
      "a",
      "--workspace",
      "b",
    ])
    == args.Script(source.File("a"), ["--workspace", "b"], options(None))
}

pub fn host_is_used_explicitly_test() {
  let host = args.Options(..user, place: args.Host)
  assert args.parse(["--host"]) == args.Shell(None, host)
  assert args.parse(["--host", "entry.eyg", "--host"])
    == args.Script(source.File("entry.eyg"), ["--host"], host)
  assert args.parse(["script", "--host", "entry.eyg"])
    == args.Script(source.File("entry.eyg"), [], host)
  assert args.parse(["chat", "--role", "reader", "--host"])
    == args.Tui(app.Chat, None, args.Options(..reader, place: args.Host))
}

pub fn an_env_file_is_for_a_workspace_test() {
  let options =
    args.Options(
      ..user,
      place: args.Workspace("project"),
      env_file: Some("dev"),
    )
  assert args.parse(["tui", "--env-file", "dev", "--workspace", "project"])
    == args.Tui(app.Shell, None, options)
  // The env file can be for the workspace that is found
  assert args.parse(["tui", "--env-file", "dev"])
    == args.Tui(app.Shell, None, args.Options(..user, env_file: Some("dev")))
  let assert args.InvalidArguments(_) =
    args.parse(["tui", "--env-file", "dev", "--host"])
  let assert args.InvalidArguments(_) =
    args.parse(["tui", "--host", "--env-file", "dev"])
}

pub fn initial_tui_and_chat_role_test() {
  assert args.parse(["tui"]) == args.Tui(app.Shell, None, user)
  assert args.parse(["chat"]) == args.Tui(app.Chat, None, user)
  assert args.parse(["chat", "--role", "reader"])
    == args.Tui(app.Chat, None, reader)
  assert args.parse(["tui", "--role", "reader"])
    == args.Tui(app.Shell, None, reader)
  assert args.parse(["tui", "--role", "reader", "entry.eyg"])
    == args.Tui(app.Shell, Some(source.File("entry.eyg")), reader)
  assert args.parse(["tui", "--role", "reader", "-c", "{}"])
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
    ["tui", "--workspace"],
    ["shell", "--workspace", "-c", "{}"],
    ["run", "--workspace", "a", "--workspace", "b", "app.eyg"],
    ["run", "--workspace", "a", "--host", "app.eyg"],
    ["run", "--host", "--workspace", "a", "app.eyg"],
    ["run", "--host"],
    ["fetch"],
    ["publish", "a"],
  ])
  let assert args.InvalidArguments(message) = args.parse(arguments)
  let assert [command, ..] = arguments
  assert string.starts_with(message, "usage: eyg " <> command)
}

pub fn signatory_inspection_commands_test() {
  assert args.parse(["signatory", "list"]) == args.SignatoryList
  assert args.parse(["signatory", "show", "personal"])
    == args.SignatoryShow("personal")
  assert string.contains(args.help_text, "signatory list")
  assert string.contains(args.help_text, "signatory show <name>")
}

pub fn malformed_signatory_commands_are_not_scripts_test() {
  let assert args.InvalidArguments(message) = args.parse(["signatory", "show"])
  assert string.starts_with(message, "usage: eyg signatory initial <name>")
  assert args.parse(["script", "signatory", "list"])
    == args.Script(source.File("signatory"), ["list"], user)
}
