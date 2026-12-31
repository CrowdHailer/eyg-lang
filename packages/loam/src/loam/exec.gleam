import gleam/javascript/promise.{type Promise}
import loam/system
import touch_grass/exec

/// Run a single foreground program using the same process scope as EYG.
pub fn run(input: exec.Input) -> Promise(Result(exec.Output, String)) {
  system.run(system.exec(input))
}
