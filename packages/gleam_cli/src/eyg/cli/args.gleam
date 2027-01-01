import eyg/cli/tui/app
import gleam/option.{type Option, None, Some}
import touch_grass/source

pub type RoleSource {
  Named(String)
  PolicyFile(String)
}

pub const user = Named("user")

const role_flags = " [--role <name> | --policy <path>]"

pub type Args {
  Shell(input: Option(source.Input), role: RoleSource)
  Tui(screen: app.Screen, input: Option(source.Input), role: RoleSource)
  Run(input: source.Input, role: RoleSource)
  Script(input: source.Input, arguments: List(String), role: RoleSource)
  Eval(input: source.Input)
  Check(input: source.Input)
  Compile(input: source.Input)
  Parse(input: source.Input)
  Rpc(role: RoleSource)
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
  case args {
    [] -> Shell(None, user)
    // TODO move to proper args parser
    ["shell", ..rest] -> {
      use role, rest <- with_role("shell", rest)
      optional("shell" <> role_flags, rest, Shell(_, role))
    }
    ["tui", ..rest] -> {
      use role, rest <- with_role("tui", rest)
      optional("tui" <> role_flags, rest, Tui(app.Shell, _, role))
    }
    // TODO should chat have the same options as TUI?
    ["chat", ..rest] -> {
      use role, rest <- with_role("chat", rest)
      case rest {
        [] -> Tui(app.Chat, None, role)
        _ -> usage("chat" <> role_flags)
      }
    }
    ["run", ..rest] -> {
      use role, rest <- with_role("run", rest)
      required("run" <> role_flags, rest, Run(_, role))
    }
    ["rpc", ..rest] -> {
      use role, rest <- with_role("rpc", rest)
      case rest {
        [] -> Rpc(role)
        _ -> usage("rpc" <> role_flags)
      }
    }
    ["script", ..rest] -> with_role("script", rest, script)
    ["eval", ..rest] -> required("eval", rest, Eval)
    ["check", ..rest] -> required("check", rest, Check)
    ["compile", ..rest] -> required("compile", rest, Compile)
    ["parse", ..rest] -> required("parse", rest, Parse)
    ["share", ..rest] -> required("share", rest, Share)
    ["fetch", cid] -> Fetch(cid:)
    ["publish", package, file] -> Publish(package:, file:)
    ["signatory", "initial", name] -> SignatoryInitial(name:)
    ["signatory", "list"] -> SignatoryList
    ["signatory", "show", alias] -> SignatoryShow(alias:)
    ["signatory", ..] ->
      usage(
        "signatory initial <name> | eyg signatory list | eyg signatory show <name>",
      )
    ["fetch", ..] -> usage("fetch <cid>")
    ["publish", ..] -> usage("publish <package> <file>")
    ["help"] | ["--help"] | ["-h"] -> Help
    ["version"] | ["--version"] | ["-V"] -> Version
    _ -> script(user, args)
  }
}

fn usage(command) {
  InvalidArguments("usage: eyg " <> command)
}

fn with_role(command, args, parse) {
  case args {
    ["--role", ..rest] -> role_argument(command, rest, Named, parse)
    ["--policy", ..rest] -> role_argument(command, rest, PolicyFile, parse)
    _ -> parse(user, args)
  }
}

fn role_argument(command, args, wrap, parse) {
  case args {
    [] | ["", ..] | ["-" <> _, ..] | [_, "--role", ..] | [_, "--policy", ..] ->
      usage(command <> role_flags)
    [value, ..rest] -> parse(wrap(value), rest)
  }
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
  rpc [options]          check and run EYG for another program, using JSON-RPC
                         messages on stdin and stdout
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
options (choose one before the program or shell configuration):
  --role <name>          use a named role (default: user)
  --policy <path>        use a policy file and show its path as the role name
environment:
  EYG_ORIGIN             override the hub origin (default: https://eyg.run)
"
