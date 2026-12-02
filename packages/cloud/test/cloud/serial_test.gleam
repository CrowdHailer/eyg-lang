import cloud/serial
import gleam/erlang/process

pub fn one_process_per_key_test() {
  let assert Ok(started) = serial.start()
  let a = serial.lookup(started.data, "a", fn() { 0 })
  assert a == serial.lookup(started.data, "a", fn() { 0 })
  assert a != serial.lookup(started.data, "b", fn() { 0 })
}

pub fn functions_run_on_the_state_in_turn_test() {
  let assert Ok(started) = serial.start()
  let counter = serial.lookup(started.data, "counter", fn() { 0 })
  assert Ok(1) == serial.call(counter, 1000, fn(n) { #(n + 1, n + 1) })
  assert Ok(2) == serial.call(counter, 1000, fn(n) { #(n + 1, n + 1) })
}

pub fn a_stopped_process_starts_again_test() {
  let assert Ok(started) = serial.start()
  let counter = serial.lookup(started.data, "counter", fn() { 0 })
  assert Ok(1) == serial.call(counter, 1000, fn(n) { #(n + 1, n + 1) })
  let assert Ok(pid) = process.subject_owner(counter)
  process.kill(pid)
  let restarted = serial.lookup(started.data, "counter", fn() { 0 })
  assert counter != restarted
  assert Ok(1) == serial.call(restarted, 1000, fn(n) { #(n + 1, n + 1) })
}

// A call to a process that stops before it replies is an error, rather than stopping the caller.
pub fn a_call_to_a_stopped_process_is_an_error_test() {
  let assert Ok(started) = serial.start()
  let sleeper = serial.lookup(started.data, "sleeper", fn() { 0 })
  let assert Ok(pid) = process.subject_owner(sleeper)
  process.spawn(fn() {
    process.sleep(50)
    process.kill(pid)
  })
  assert Error(Nil)
    == serial.call(sleeper, 5000, fn(n) {
      process.sleep(5000)
      #(n, n)
    })
}
