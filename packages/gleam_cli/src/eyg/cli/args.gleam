import gleam/option.{type Option, None, Some}
import touch_grass/source

pub type Args {
  Shell(Option(source.Input))
  Tui(Option(source.Input))
  Chat
  Run(input: source.Input)
  Script(input: source.Input, arguments: List(String))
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
  Overlay(input: source.Input)
  InvalidArguments(message: String)
  Help
  Version
}

pub fn parse(args) {
  case args {
    [] -> Shell(None)
    // TODO move to proper args parser
    ["shell", ..rest] -> optional("shell", rest, Shell)
    ["tui", ..rest] -> optional("tui", rest, Tui)
    // TODO should chat have the same options as TUI?
    ["chat"] -> Chat
    ["run", ..rest] -> required("run", rest, Run)
    ["script", ..rest] -> script(rest)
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
    ["chat", ..] -> usage("chat")
    ["overlay"] | ["overlay", "--help"] | ["overlay", "-h"] ->
      InvalidArguments(
        "usage: eyg overlay <file> | eyg overlay -c <code> | eyg overlay -",
      )
    ["overlay", "-c", code] | ["overlay", "--code", code] ->
      Overlay(source.Code(code))
    ["overlay", "-"] | ["overlay", "--stdin"] -> Overlay(source.Stdin)
    ["overlay", file] -> Overlay(source.File(file))
    // overlay doesn't support using a release or content reference as auth should not be included
    ["fetch", ..] -> usage("fetch <cid>")
    ["publish", ..] -> usage("publish <package> <file>")
    ["help"] | ["--help"] | ["-h"] -> Help
    ["version"] | ["--version"] | ["-V"] -> Version
    _ -> script(args)
  }
}

fn usage(command) {
  InvalidArguments("usage: eyg " <> command)
}

fn script(args) {
  case program(args) {
    Ok(#(input, arguments)) -> Script(input:, arguments:)
    Error(Nil) -> usage("script <file> [args...]")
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
  shell                  start a shell
  shell <file>           start a shell with the file as shell config
  shell #<mod>, @<pkg>   start a shell with a module or package as shell config
  shell -, --stdin       start a shell with stdin as shell config
  shell -c, --code <code>start a shell with inline shell config
  tui                    start the structural shell, /chat switches to the agent
  tui <file>             start a tui with the file as shell config
  tui #<mod>, @<pkg>     start a tui with a module or package as shell config
  tui -, --stdin         start a tui with stdin as shell config
  tui -c, --code <code>  start a tui with inline shell config
  chat                   chat with the agent, /shell switches to the structural shell
  script <file>          run the script from the provided file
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
  run <file>             run EYG source from file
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
  overlay <file>         start an overlay session with config file
  overlay -, --stdin     start an overlay session with config from stdin
  overlay -c, --code <code>
                         start an overlay session with inline config
  help, --help, -h       show this message
  version, --version, -V show the eyg version
environment:
  EYG_ORIGIN             override the hub origin (default: https://eyg.run)
"
