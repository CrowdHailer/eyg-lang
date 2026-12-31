//// The host owns slot lifetimes, never the application model. Task identity
//// is local to this one call. The sandbox can decline a session without
//// evaluating a single task or acquiring the terminal.

import eyg/interpreter/state
import gleam/javascript/promise.{type Promise}
import touch_grass/source

pub type Value =
  state.Value(source.Location)

pub type Slot

pub type Terminal

pub type Task {
  Task(id: String, run: fn(Slot) -> Promise(Result(Value, String)))
}

pub type Plan {
  Plan(state: Value, tasks: List(Task))
}

pub type Session {
  Session(
    initial: Plan,
    update: fn(Terminal, Value, Value) -> Result(Plan, String),
  )
}

@external(javascript, "./reactor_ffi.mjs", "run")
pub fn run(
  session: Session,
  embedded embedded: Bool,
) -> Promise(Result(Value, String))
