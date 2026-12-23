import eyg/interpreter/evaluation
import gleam/string
import plinthx/node/fs
import plinthx/node/path
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/source

pub const choices = [
  #("read-only", "read project files"),
  #("project-write", "also write and append project files"),
  #("custom", "restore trusted .overlay.eyg policy"),
]

// File gates pass the normalized path to the TUI host for a symlink check.
pub fn builtin(write) {
  let gate = case write {
    True -> "pass"
    False -> "deny"
  }
  "let pass = (x) -> { Pass(x) }
let deny = (_) -> { Mock(Error(\"Denied by policy\")) }
{
 append_file: " <> gate <> ", write_file: " <> gate <> ",
 create_key: deny, cwd: pass, delete_file: deny,
 env: (_) -> { Mock(None({})) }, exec: deny, exit: pass,
 fetch: deny, flip: pass, make_directory: deny, now: pass,
 random: pass, read_directory: pass, read_file: pass,
 sleep: pass, standard_error: pass, standard_in: deny, standard_out: pass
}"
}

pub fn prepare(name, custom) {
  case name {
    "custom" -> Ok(custom)
    "read-only" | "project-write" ->
      case
        policy.prepare(
          builtin(name == "project-write"),
          source.Inline,
          computer.policy_spec(),
        )
      {
        evaluation.Done(result) -> result
        _ -> Error("Policy must be pure")
      }
    _ -> Error("Choose a listed policy")
  }
}

fn inside(cwd, file) {
  let relative = path.relative(cwd, file)
  case path.is_absolute(relative) {
    True -> False
    False ->
      relative
      |> string.split(path.separator())
      |> check_parts(cwd, _)
  }
}

fn check_parts(base, parts) {
  case parts {
    [] -> True
    ["." <> _, ..] -> False
    [name, ..rest] -> {
      let next = path.join(base, name)
      case fs.lstat(next) {
        Error("ENOENT") -> check_parts(next, rest)
        Error(_) -> False
        Ok(stat) ->
          case fs.is_directory(stat) {
            True -> check_parts(next, rest)
            False -> rest == [] && fs.is_file(stat) && fs.nlink(stat) == 1
          }
      }
    }
  }
}

pub fn allowed(cwd, effect) {
  case effect {
    computer.ReadDirectory(path) -> inside(cwd, path)
    computer.ReadFile(input) -> inside(cwd, input.path)
    computer.WriteFile(input) -> inside(cwd, input.path)
    computer.AppendFile(input) -> inside(cwd, input.path)
    _ -> True
  }
}
