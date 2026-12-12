import cloud/apex/context as apex
import cloud/compute
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/schedule
import cloud/helpers
import cloud/storage
import cloud/storage/data/box.{Box} as _
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/duration
import gleam/time/timestamp
import ogre/origin
import unixfs/mfs

// A configuration with a schedule for each name, cron and the body of its run function.
fn config(schedules: List(#(String, String, String))) {
  let fields =
    list.map(schedules, fn(schedule) {
      let #(name, cron, body) = schedule
      name <> ": {cron: \"" <> cron <> "\", run: (_) -> { " <> body <> " }}"
    })
  "{schedules: {" <> string.join(fields, ", ") <> "}}"
}

// Write the configuration and return the root of the box's files.
fn write_config(context, box, text) {
  let seq = case storage.get_box_revisions(context, box) {
    Ok([revision, ..]) -> Some(revision.seq)
    _ -> None
  }
  let assert Ok(revision) =
    box.edit_file_at(
      context,
      origin.https("eyg.test"),
      box.Pointer(box, seq),
      compute.write(_, config_path(), <<text:utf8>>),
    )
  let assert Ok(root) = storage.run(context, mfs.get(revision.root))
  root
}

// 20 seconds after half past nine, UTC.
fn at(minutes) {
  timestamp.from_unix_seconds(1_795_426_220)
  |> timestamp.add(duration.minutes(minutes))
}

pub fn read_config_test() {
  let context = helpers.context()
  let assert Ok(Box(id: box, ..)) = compute.create_named_box(context, "home")
  let root =
    write_config(
      context,
      box,
      config([#("b", "0 8 * * *", "1"), #("a", "* * * * *", "2")]),
    )
  assert Ok([
      schedule.Schedule("a", "* * * * *"),
      schedule.Schedule("b", "0 8 * * *"),
    ])
    == schedule.read(context, root)
  assert "let {schedules} = import \"./_box/config.eyg\"\nschedules.a.run({})"
    == schedule.code(schedule.Schedule("a", "* * * * *"))
  // A configuration without schedules, or that does not say when a schedule runs.
  let root = write_config(context, box, "{}")
  assert Ok([]) == schedule.read(context, root)
  let root = write_config(context, box, "{schedules: {a: {run: (_) -> { 1 }}}}")
  let assert Error(_) = schedule.read(context, root)
  // Files without a configuration have no schedules.
  assert Ok([]) == schedule.read(context, mfs.Directory([]))
}

pub fn next_test() {
  // The next whole hour after 09:30:20.
  assert schedule.next("0 * * * *", at(0))
    == Ok(timestamp.from_unix_seconds(1_795_428_000))
  let assert Error(_) = schedule.next("every day", at(0))
}

pub fn run_once_when_due_test() {
  let context = helpers.context()
  let assert Ok(Box(id: box, ..)) = compute.create_named_box(context, "home")
  let due = fn(root, minutes) { schedule.due(context, box, root, at(minutes)) }
  let root =
    write_config(context, box, config([#("each", "*/10 * * * *", "1")]))
  // A new schedule first runs at the next time its cron matches.
  assert Ok([]) == due(root, 0)
  assert Ok([]) == due(root, 5)
  let each = schedule.Schedule("each", "*/10 * * * *")
  assert Ok([schedule.Run(box, each)]) == due(root, 10)
  // A run is claimed once.
  assert Ok([]) == due(root, 10)
  assert Ok([]) == due(root, 15)
  // A run that was missed runs once.
  assert Ok([schedule.Run(box, each)]) == due(root, 45)
  assert Ok([]) == due(root, 45)

  // A changed schedule starts again from its next match.
  let root = write_config(context, box, config([#("each", "0 * * * *", "2")]))
  assert Ok([]) == due(root, 46)
  assert Ok([]) == due(root, 50)
  let assert Ok([
    schedule.Run(schedule: schedule.Schedule("each", "0 * * * *"), ..),
  ]) = due(root, 90)

  let root = write_config(context, box, config([#("bad", "never", "1")]))
  let assert Error(_) = due(root, 90)
}

pub fn run_code_in_the_box_test() {
  let service = helpers.apex_context()
  let #(_, organisation) = helpers.member(service.conn)
  let context = apex.storage(service, organisation)
  let assert Ok(Box(id: box, ..)) =
    compute.create_named_box(context, "schedules")
  let code =
    "perform WriteFile({path: \"/ran.txt\", contents: !string_to_binary(\"ran\")})"
  let _ = write_config(context, box, config([#("write", "* * * * *", code)]))
  let write = schedule.Schedule("write", "* * * * *")
  let tick = fn(minutes) {
    schedule.tick(
      service.conn,
      apex.storage(service, _),
      service.hub,
      service.terminals,
      at(minutes),
    )
  }
  tick(0)
  tick(1)
  wait_until(fn() { file(context, box, "/ran.txt") == Ok(<<"ran">>) }, 50)
  // The run is the code of a terminal of its own in the box.
  let assert [terminal] = ephemeral.list(service.terminals, organisation, box)
  assert Ok(Some(ephemeral.Turn(schedule.code(write), Some(Ok("Ok({})")))))
    == ephemeral.wait(service.terminals, organisation, terminal, 1000)
}

fn file(context, box, path) {
  case storage.get_box_revisions(context, box) {
    Ok([revision, ..]) -> {
      let assert Ok(path) = mfs.path(path)
      let read = {
        use root <- mfs.then(mfs.get(revision.root))
        mfs.read(root, path)
      }
      case storage.run(context, read) {
        Ok(Ok(bytes)) -> Ok(bytes)
        _ -> Error(Nil)
      }
    }
    _ -> Error(Nil)
  }
}

fn wait_until(check, attempts) {
  case check() {
    True -> Nil
    False if attempts > 0 -> {
      process.sleep(100)
      wait_until(check, attempts - 1)
    }
    False -> panic as "condition was not met"
  }
}

fn config_path() {
  let assert Ok(path) = mfs.path(schedule.config)
  path
}
