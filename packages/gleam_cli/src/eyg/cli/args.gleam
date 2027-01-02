import eyg/cli/tui/app
import gleam/option.{type Option, None, Some}
import gleam/string
import touch_grass/source

pub type RoleSource {
  Named(String)
  PolicyFile(String)
}

/// Where programs run.
pub type Place {
  /// The nearest workspace to the current directory, or the host if it is not in one.
  Nearest
  Workspace(path: String)
  Host
}

/// What programs can use.
pub type Options {
  Options(place: Place, env_file: Option(String), role: Option(RoleSource))
}

pub const user = Options(place: Nearest, env_file: None, role: None)

const option_flags =
  " [--host | --workspace <path>] [--env-file <path>] [--role <name> | --policy <path>]"

pub type Args {
  Shell(input: Option(source.Input), options: Options)
  Tui(screen: app.Screen, input: Option(source.Input), options: Options)
  Run(input: source.Input, options: Options)
  Script(input: source.Input, arguments: List(String), options: Options)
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
  case args {
    [] -> Shell(None, user)
    // TODO move to proper args parser
    ["shell", ..rest] -> {
      use options, rest <- with_options("shell", rest)
      optional("shell" <> option_flags, rest, Shell(_, options))
    }
    ["tui", ..rest] -> {
      use options, rest <- with_options("tui", rest)
      optional("tui" <> option_flags, rest, Tui(app.Shell, _, options))
    }
    // TODO should chat have the same options as TUI?
    ["chat", ..rest] -> {
      use options, rest <- with_options("chat", rest)
      case rest {
        [] -> Tui(app.Chat, None, options)
        _ -> usage("chat" <> option_flags)
      }
    }
    ["run", ..rest] -> {
      use options, rest <- with_options("run", rest)
      required("run" <> option_flags, rest, Run(_, options))
    }
    ["script", ..rest] -> with_options("script", rest, script)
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
    _ -> {
      use options, rest <- with_options("", args)
      case rest {
        [] -> Shell(None, options)
        _ -> script(options, rest)
      }
    }
  }
}

fn usage(command) {
  InvalidArguments("usage: eyg " <> string.trim_start(command))
}

fn with_options(command, args, parse) {
  do_options(command, args, user, parse)
}

fn do_options(command, args, options: Options, parse) {
  let set = fn(wrap) {
    case args {
      [] | [_] | [_, "", ..] | [_, "-" <> _, ..] ->
        usage(command <> option_flags)
      [_, value, ..rest] -> do_options(command, rest, wrap(value), parse)
    }
  }
  case args, options {
    ["--host", ..rest], Options(place: Nearest, ..) ->
      do_options(command, rest, Options(..options, place: Host), parse)
    ["--workspace", ..], Options(place: Nearest, ..) ->
      set(fn(path) { Options(..options, place: Workspace(path)) })
    ["--env-file", ..], Options(env_file: None, ..) ->
      set(fn(path) { Options(..options, env_file: Some(path)) })
    ["--role", ..], Options(role: None, ..) ->
      set(fn(name) { Options(..options, role: Some(Named(name))) })
    ["--policy", ..], Options(role: None, ..) ->
      set(fn(path) { Options(..options, role: Some(PolicyFile(path))) })
    ["--host", ..], _
    | ["--workspace", ..], _
    | ["--env-file", ..], _
    | ["--role", ..], _
    | ["--policy", ..], _
    | _, Options(place: Host, env_file: Some(_), ..)
    -> usage(command <> option_flags)
    _, _ -> parse(options, args)
  }
}

fn script(options, args) {
  case program(args) {
    Ok(#(input, arguments)) -> Script(input:, arguments:, options:)
    Error(Nil) -> usage("script" <> option_flags <> " <program> [args...]")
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
  [options]              start a shell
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
  [options] <file> [args...]
                         run a script with the remaining CLI args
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
  --host                 use the whole computer, when started in a workspace
  --workspace <path>     use a directory as the whole filesystem, with the roles
                         in its .eyg/roles and without your environment or programs
                         (default: the nearest directory with a .eyg directory)
  --env-file <path>      the environment of the workspace, KEY=value on each line
  --role <name>          use a named role (default: user)
  --policy <path>        use a policy file and show its path as the role name
environment:
  EYG_ORIGIN             override the hub origin (default: https://eyg.run)
"
