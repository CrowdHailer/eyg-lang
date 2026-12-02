//// Terminals for tests, turns are run directly.

import cloud/compute.{type Context}
import cloud/compute/terminal
import cloud/helpers
import cloud/serial
import cloud/storage
import cloud/storage/data.{type Terminal}
import gleam/list
import gleam/option.{None}

/// A terminal in a new box called "home".
pub fn terminal(context: Context) {
  let home = helpers.box(context.storage, "home")
  let assert Ok(terminal) = terminal.start(context.storage, home.pointer.id)
  terminal
}

pub fn entries(context: Context, terminal: Terminal) {
  let assert Ok(history) = terminal.history(context.storage, terminal)
  list.map(history, fn(entry) { entry.1 })
}

pub fn process(context: Context, terminal: Terminal) {
  serial.lookup(context.terminals, terminal.id, fn() { None })
}

pub fn run(context, terminal, code) {
  turn(context, terminal, terminal.Code(code))
}

pub fn turn(context, terminal, input) {
  terminal.send(context, terminal, input)
}

/// A new terminal in the same box with the first `length` entries of the terminal's journal,
/// as if the terminal had stopped there.
pub fn prefix(context: Context, terminal: Terminal, length: Int) {
  let assert Ok(copy) = terminal.start(context.storage, terminal.box)
  list.take(entries(context, terminal), length)
  |> list.each(fn(entry) {
    let assert Ok(_) =
      data.TerminalRecorded(terminal_id: copy.id, entry:)
      |> storage.append_after_latest(context.storage, _)
  })
  copy
}
