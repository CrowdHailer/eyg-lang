//// The effects available to a program running on a computer.
//// 
//// ## Naming
//// Name "computer" is not great as lots of things are computers.
//// This is the default based on some assumption, so a machine with filesystem etc.
//// Is posix a better name, I've not dived in that deeply and maybe Linux etc is not very Posix.

import eyg/interpreter/state
import gleam/http/request.{type Request}
import touch_grass as tg
import touch_grass/cryptography/create_key
import touch_grass/cryptography/hash
import touch_grass/cryptography/sign
import touch_grass/exec
import touch_grass/file_system/append_file
import touch_grass/file_system/read_file
import touch_grass/file_system/write_file
import touch_grass/interface
import touch_grass/policy
import touch_grass/wasi_call
import touch_grass/wasi_exec

/// The case effect requested before any processing.
/// 
/// Does not have an Abort that is a helpful tools that is based on top of Exit in this circumstance.
/// 
/// Should CreateKey end up in an assumption of workspace platform.
pub type Effect {
  AppendFile(append_file.Input)
  CreateKey(create_key.Algorithm)
  Cwd
  DecodeJson(BitArray)
  DeleteFile(path: String)
  Env(name: String)
  Exec(exec.Input)
  Exit(status: Int)
  EygParse(source: String)
  Fetch(Request(BitArray))
  Flip
  Hash(hash.Input)
  MakeDirectory(path: String)
  Now
  Random(Int)
  ReadDirectory(path: String)
  ReadFile(read_file.Input)
  Sign(sign.Request)
  Sleep(Int)
  StandardError(String)
  StandardIn
  StandardOut(String)
  WasiCall(wasi_call.Input)
  WasiExec(wasi_exec.Input)
  WriteFile(write_file.Input)
}

pub fn cast(
  label: String,
  lift: state.Value(m),
) -> Result(Effect, state.Reason(m)) {
  interface.cast(effects(), label, lift)
}

/// The complete computer harness.
pub fn effects() -> interface.Harness(Effect, meta) {
  [
    tg.append_file() |> tg.map(AppendFile),
    tg.create_key() |> tg.map(CreateKey),
    tg.cwd() |> tg.replace(Cwd),
    tg.decode_json() |> tg.map(DecodeJson),
    tg.delete_file() |> tg.map(DeleteFile),
    tg.env() |> tg.map(Env),
    tg.exec() |> tg.map(Exec),
    tg.exit() |> tg.map(Exit),
    tg.eyg_parse() |> tg.map(EygParse),
    tg.fetch() |> tg.map(Fetch),
    tg.flip() |> tg.replace(Flip),
    tg.hash() |> tg.map(Hash),
    tg.make_directory() |> tg.map(MakeDirectory),
    tg.now() |> tg.replace(Now),
    tg.random() |> tg.map(Random),
    tg.read_directory() |> tg.map(ReadDirectory),
    tg.read_file() |> tg.map(ReadFile),
    tg.sign() |> tg.map(Sign),
    tg.sleep() |> tg.map(Sleep),
    tg.standard_error() |> tg.map(StandardError),
    tg.standard_in() |> tg.replace(StandardIn),
    tg.standard_out() |> tg.map(StandardOut),
    tg.wasi_call() |> tg.map(WasiCall),
    tg.wasi_exec() |> tg.map(WasiExec),
    tg.write_file() |> tg.map(WriteFile),
  ]
}

/// The shape and types of the policy rules for the interface
pub fn policy_spec() -> List(#(interface.Interface(Effect, a), policy.Rule)) {
  policy.match_rules(effects(), rule_mapping)
}

// Only deterministic computations over supplied values bypass policy.
// Randomness and process termination are observable effects, even without file IO.
const rule_mapping = [
  #("AppendFile", policy.PolicyField("append_file")),
  #("CreateKey", policy.PolicyField("create_key")),
  #("CWD", policy.PolicyField("cwd")),
  #("DecodeJSON", policy.Unchecked),
  #("DeleteFile", policy.PolicyField("delete_file")),
  #("Env", policy.PolicyField("env")),
  #("Exec", policy.PolicyField("exec")),
  #("Exit", policy.PolicyField("exit")),
  #("EYGParse", policy.Unchecked),
  #("Fetch", policy.PolicyField("fetch")),
  #("Flip", policy.PolicyField("flip")),
  #("Hash", policy.Unchecked),
  #("MakeDirectory", policy.PolicyField("make_directory")),
  #("Now", policy.PolicyField("now")),
  #("Random", policy.PolicyField("random")),
  #("ReadDirectory", policy.PolicyField("read_directory")),
  #("ReadFile", policy.PolicyField("read_file")),
  #("Sign", policy.Unchecked),
  #("Sleep", policy.PolicyField("sleep")),
  #("StandardError", policy.PolicyField("standard_error")),
  #("StandardIn", policy.PolicyField("standard_in")),
  #("StandardOut", policy.PolicyField("standard_out")),
  #("WasiCall", policy.Unchecked),
  #("WasiExec", policy.PolicyField("wasi_exec")),
  #("WriteFile", policy.PolicyField("write_file")),
]
