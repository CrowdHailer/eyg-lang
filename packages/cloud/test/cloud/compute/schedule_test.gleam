import cloud/compute/box
import cloud/compute/context.{type Context, type Revision}
import cloud/compute/schedule
import cloud/compute/terminal
import cloud/file_system
import cloud/helpers
import cloud/service
import cloud/terminal_helpers
import gleam/erlang/process
import gleam/list

import gleam/string
import gleam/time/duration
import gleam/time/timestamp
import unixfs/mfs

// A configuration with a schedule for each name, schedule and the body of its run function.
fn config(schedules: List(#(String, String, String))) {
  let fields =
    list.map(schedules, fn(schedule) {
      let #(name, schedule, body) = schedule
      name <> ": {cron: \"" <> schedule <> "\", run: (_) -> { " <> body <> " }}"
    })
  "{schedules: {" <> string.join(fields, ", ") <> "}}"
}

fn write_schedules(context, home, schedules) {
  write_config(context, home, config(schedules))
}

fn write_config(context, home: Revision, text) {
  let assert Ok(box) =
    box.change(context, home.id, fn(root) {
      // A new box has no files, the configuration's directory is made first.
      use root <- mfs.then(file_system.make_directory(root, "/_box"))
      use root <- mfs.try(root)
      file_system.write(root, schedule.config, <<text:utf8>>)
    })
  box
}

// 20 seconds after half past nine, UTC.
fn at(minutes) {
  timestamp.from_unix_seconds(1_795_426_220)
  |> timestamp.add(duration.minutes(minutes))
}

pub fn read_config_test() {
  let context = helpers.running(helpers.context())
  let assert Ok(home) =
    box.latest(context.storage, helpers.box(context.storage, "home").pointer.id)
  // A new box has a configuration without schedules.
  assert Ok([]) == schedule.read(context, home.root)
  let home =
    write_schedules(context, home, [
      #("b", "0 8 * * *", "1"),
      #("a", "* * * * *", "2"),
    ])
  assert Ok([
      schedule.Schedule("a", "* * * * *"),
      schedule.Schedule("b", "0 8 * * *"),
    ])
    == schedule.read(context, home.root)
  assert "let {schedules} = import \"./_box/config.eyg\"\nschedules.a.run({})"
    == schedule.code(schedule.Schedule("a", "* * * * *"))
  // A configuration without schedules, or that does not say when a schedule runs.
  let home = write_config(context, home, "{}")
  assert Ok([]) == schedule.read(context, home.root)
  let home =
    write_config(context, home, "{schedules: {a: {run: (_) -> { 1 }}}}")
  let assert Error(_) = schedule.read(context, home.root)
  // A box without a configuration has no schedules.
  let assert Ok(home) =
    box.change(context, home.id, fn(root) {
      file_system.delete(root, schedule.config)
    })
  assert Ok([]) == schedule.read(context, home.root)
}

pub fn next_test() {
  // The next whole hour after 09:30:20.
  assert schedule.next("0 * * * *", at(0))
    == Ok(timestamp.from_unix_seconds(1_795_428_000))
  let assert Error(_) = schedule.next("every day", at(0))
}

pub fn run_once_when_due_test() {
  let context = helpers.running(helpers.context())
  let assert Ok(home) =
    box.latest(context.storage, helpers.box(context.storage, "home").pointer.id)
  // A box without schedules.
  assert Ok([]) == schedule.due(context, home, at(0))

  let home = write_schedules(context, home, [#("each", "*/10 * * * *", "1")])
  // A new schedule first runs at the next time its schedule matches.
  assert Ok([]) == schedule.due(context, home, at(0))
  assert Ok([]) == schedule.due(context, home, at(5))
  let assert Ok([
    schedule.Run(schedule: schedule.Schedule(name: "each", ..), terminal:, ..),
  ]) = schedule.due(context, home, at(10))
  // A run is claimed once.
  assert Ok([]) == schedule.due(context, home, at(10))
  // A run that was missed runs once.
  assert Ok([
      schedule.Run(home.id, schedule.Schedule("each", "*/10 * * * *"), terminal),
    ])
    == schedule.due(context, home, at(45))
  assert Ok([]) == schedule.due(context, home, at(45))

  // A changed schedule starts again from its next match, in the same terminal.
  let home = write_schedules(context, home, [#("each", "0 * * * *", "2")])
  assert Ok([]) == schedule.due(context, home, at(46))
  assert Ok([]) == schedule.due(context, home, at(50))
  assert Ok([
      schedule.Run(home.id, schedule.Schedule("each", "0 * * * *"), terminal),
    ])
    == schedule.due(context, home, at(90))

  let home = write_schedules(context, home, [#("bad", "never", "1")])
  let assert Error(_) = schedule.due(context, home, at(90))
}

pub fn run_code_in_the_box_test() {
  let system = helpers.system()
  let context = service.compute(system, helpers.organisation("org"))
  let assert Ok(home) =
    box.latest(
      context.storage,
      helpers.box(context.storage, helpers.unique("schedules")).pointer.id,
    )
  let code =
    "perform WriteFile({path: \"/ran.txt\", contents: !string_to_binary(\"ran\")})"
  let _ = write_schedules(context, home, [#("write", "* * * * *", code)])
  schedule.tick(system, at(0))
  schedule.tick(system, at(1))
  let assert Ok(home) = wait(context, home, 50)
  assert Ok(Ok(<<"ran">>))
    == box.files(context.storage, file_system.read(home.root, "/ran.txt"))
  // The turn is in the schedule's terminal in the box.
  let assert Ok([schedule.Run(terminal:, ..)]) =
    schedule.due(context, home, at(2))
  let assert Ok(terminal) = terminal.find(context.storage, terminal)
  assert terminal_helpers.entries(context, terminal) != []
}

// The box once the schedule has written its file.
fn wait(context: Context, home: Revision, tries) {
  let assert Ok(home) = box.latest(context.storage, home.id)
  case
    box.files(context.storage, file_system.read(home.root, "/ran.txt")),
    tries
  {
    Ok(Ok(_)), _ -> Ok(home)
    _, 0 -> Error(Nil)
    _, _ -> {
      process.sleep(100)
      wait(context, home, tries - 1)
    }
  }
}
