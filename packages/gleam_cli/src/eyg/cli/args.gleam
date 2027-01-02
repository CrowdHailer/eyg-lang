import eyg/cli/tui/app
import gleam/option.{type Option, None, Some}
import touch_grass/source

pub type RoleSource {
  Named(String)
  PolicyFile(String)
}

pub const user = Named("user")

const role_flags =
  " [--workspace <path> | --escape] [--env-file <file>] [--role <name> | --policy <path>]"

pub type Mode {
  Discover
  Workspace(String)
  Escape
}

pub type Launch {
  Launch(mode: Mode, env_file: Option(String), command: Args)
}

pub type Args {
  Shell(input: Option(source.Input), role: RoleSource)
  Tui(screen: app.Screen, input: Option(source.Input), role: RoleSource)
  Run(input: source.Input, role: RoleSource)
  Script(input: source.Input, arguments: List(String), role: RoleSource)
  Eval(input: source.Input)
  Check(input: source.Input)
  Compile(input: source.Input)
  Parse(input: source.Input)
  Share(input: source.Input)
  Fetch(cid: String)
  SignatoryInitial(name: String)
  SignatoryList
  SignatoryShow(alias: String)
  Publish(package: String, file: String)
  InvalidArguments(message: String)
  Help
  Version
}

pub fn parse(args) {
  options(args, "", Discover, None, None)
}

// Stop parsing options at the first program. Everything after it belongs to
// the script, including any flags that happen to have the same spelling.
fn options(args, command, root, env_file, role) {
  let invalid = Launch(Discover, None, usage(command <> role_flags))
  case args {
    ["--escape", ..rest] ->
      case root, env_file {
        Discover, None -> options(rest, command, Escape, None, role)
        _, _ -> invalid
      }
    [flag, ..rest]
      if flag == "--role"
      || flag == "--policy"
      || flag == "--workspace"
      || flag == "--env-file"
    -> {
      case rest {
        [] | ["", ..] | ["-" <> _, ..] -> invalid
        [value, ..rest] ->
          case flag, root, env_file, role {
            "--workspace", Discover, _, _ ->
              options(rest, command, Workspace(value), env_file, role)
            "--env-file", _, None, _ if root != Escape ->
              options(rest, command, root, Some(value), role)
            "--role", _, _, None ->
              options(rest, command, root, env_file, Some(Named(value)))
            "--policy", _, _, None ->
              options(rest, command, root, env_file, Some(PolicyFile(value)))
            _, _, _, _ -> invalid
          }
      }
    }
    [name, ..rest]
      if command == ""
      && {
        name == "shell"
        || name == "tui"
        || name == "chat"
        || name == "run"
        || name == "script"
        || name == "eval"
        || name == "check"
        || name == "compile"
        || name == "parse"
        || name == "share"
        || name == "fetch"
        || name == "publish"
        || name == "signatory"
      }
    -> options(rest, name, root, env_file, role)
    _ -> Launch(root, env_file, command_args(command, args, role))
  }
}

fn command_args(command, args, selection) {
  let role = option.unwrap(selection, user)
  case command, args {
    "", [] -> Shell(None, role)
    "shell", rest -> optional("shell" <> role_flags, rest, Shell(_, role))
    "tui", rest -> optional("tui" <> role_flags, rest, Tui(app.Shell, _, role))
    "chat", [] -> Tui(app.Chat, None, role)
    "chat", _ -> usage("chat" <> role_flags)
    "run", rest -> required("run" <> role_flags, rest, Run(_, role))
    "script", rest -> script(role, rest)
    "", ["help"] | "", ["--help"] | "", ["-h"] -> Help
    "", ["version"] | "", ["--version"] | "", ["-V"] -> Version
    "", _ -> script(role, args)
    _, _ if selection != None ->
      usage(command <> " does not accept --role or --policy")
    "eval", rest -> required("eval", rest, Eval)
    "check", rest -> required("check", rest, Check)
    "compile", rest -> required("compile", rest, Compile)
    "parse", rest -> required("parse", rest, Parse)
    "share", rest -> required("share", rest, Share)
    "fetch", [cid] -> Fetch(cid:)
    "publish", [package, file] -> Publish(package:, file:)
    "signatory", ["initial", name] -> SignatoryInitial(name:)
    "signatory", ["list"] -> SignatoryList
    "signatory", ["show", alias] -> SignatoryShow(alias:)
    "signatory", _ ->
      usage(
        "signatory initial <name> | eyg signatory list | eyg signatory show <name>",
      )
    "fetch", _ -> usage("fetch <cid>")
    "publish", _ -> usage("publish <package> <file>")
    _, _ -> usage(command)
  }
}

fn usage(command) {
  InvalidArguments("usage: eyg " <> command)
}

fn script(role, args) {
  case program(args) {
    Ok(#(input, arguments)) -> Script(input:, arguments:, role:)
    Error(Nil) -> usage("script" <> role_flags <> " <program> [args...]")
  }
}

fn required(command, args, wrap) {
  case program(args) {
    Ok(#(input, [])) -> wrap(input)
    _ ->
      usage(
        command
        <> " <program>\nA program is a file, #<cid>, @<package>, - to read stdin or -c <code>",
      )
  }
}

fn optional(command, args, wrap) {
  case args {
    [] -> wrap(None)
    _ -> required(command, args, fn(input) { wrap(Some(input)) })
  }
}

/// The program that a command uses and the arguments that follow it.
fn program(args) {
  case args {
    ["-c", code, ..rest] | ["--code", code, ..rest] ->
      Ok(#(source.Code(code), rest))
    ["-", ..rest] | ["--stdin", ..rest] -> Ok(#(source.Stdin, rest))
    ["#" <> _ as code, ..rest] | ["@" <> _ as code, ..rest] ->
      Ok(#(source.Code(code), rest))
    // A mistyped workspace flag must never select a local script.
    ["-" <> _, ..] -> Error(Nil)
    [file, ..rest] -> Ok(#(source.File(file), rest))
    [] -> Error(Nil)
  }
}

pub const help_text =
  "eyg — run EYG programs and interact with the EYG hub
usage: eyg [<command> [<args>]]
commands:
  (no args)              start a shell
  shell [options]        start a shell
  shell <file>           start a shell with the file as shell config
  shell #<mod>, @<pkg>   start a shell with a module or package as shell config
  shell -, --stdin       start a shell with stdin as shell config
  shell -c, --code <code>start a shell with inline shell config
  tui [options]          start the structural shell, /chat switches to the agent
  tui <file>             start a tui with the file as shell config
  tui #<mod>, @<pkg>     start a tui with a module or package as shell config
  tui -, --stdin         start a tui with stdin as shell config
  tui -c, --code <code>  start a tui with inline shell config
  chat [options]         chat with the agent, /shell switches to the structural shell
  script [options] <program> [args...]
                         run the script with the remaining CLI args
  script -, --stdin      run a script read from stdin
  script -c, --code <code>
  script #<mod>, @<pkg>  run a script from a module or package
                         run a script from inline source
  <file> [args...]       run a script with the remaining CLI args
  #<cid> [args...]       run a script fetched by content id
  @<pkg> [args...]       run a script from a published package
  eval <file>            evaluate and print an expression with no side effects
  eval -, --stdin        evaluate EYG source read from stdin
  eval -c, --code <code> evaluate inline EYG source with no side effects
  eval #<mod>, @<pkg>    evaluate a module or package
  check <file>           type check a script
  check -, --stdin       type check EYG source read from stdin
  check -c, --code <code>type check inline EYG source
  check #<mod>, @<pkg>   type check a module or package
  run [options] <program>
                         run EYG source with effects
  run -, --stdin         run EYG source read from stdin
  run -c, --code <code>  run inline EYG source
  run #<mod>, @<pkg>     run a module or package
  compile <file>         compile a script to JavaScript
  compile -, --stdin     compile EYG source read from stdin
  compile -c, --code <code>
                         compile inline EYG source to JavaScript
  compile #<mod>, @<pkg> Compile a module or package to JavaScript
  parse <file>           parse EYG source from file and write JSON to stdout
  parse -, --stdin       parse EYG source read from stdin and write JSON to stdout
  parse -c, --code <code>parse inline EYG source and write JSON to stdout
  parse #<mod>, @<pkg>   parse a module or package and write JSON to stdout
  share <file>           share EYG source from file
  share -, --stdin       share EYG source read from stdin
  share -c, --code <code>share inline EYG source
  fetch <cid>            fetch a module by content id
  publish <pkg> <file>   publish a module under a package name
  signatory initial <n>  create a signatory principal called <n>
  signatory list         list local signatory metadata and current hub status
  signatory show <name>  show signatory metadata and complete hub event history
  help, --help, -h       show this message
  version, --version, -V show the eyg version
options (before the program or shell configuration):
  By default the nearest .eyg directory selects a workspace rooted at its parent.
  --workspace <path>     explicitly use this directory as / with an empty env and no Exec
  --escape               bypass discovery and allow host files, environment and Exec
  --env-file <file>      load workspace variables from .eyg/env or a host file outside the root
  --role <name>          use a named role (default: user)
  --policy <path>        use a policy file and show its path as the role name
environment:
  EYG_ORIGIN             override the hub origin (default: https://eyg.run)
"
