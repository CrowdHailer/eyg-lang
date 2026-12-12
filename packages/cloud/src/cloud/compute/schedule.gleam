//// Schedules run code in a named box on a schedule.
////
//// A box's schedules are in its `/_box/config.eyg` module, so they are changed as any other file, by a terminal or chat in the box,
//// and the box only accepts them if they type check. The module is a record, its `schedules` field has a field for each schedule.
//// A schedule is a record with a `cron` expression in UTC, and a `run` function that is called with an empty record.
////
//// ```eyg
//// {schedules: {hacker_news: {cron: "7 8 * * *", run: import "../hn.eyg"}}}
//// ```
////
//// Each run is the code of an ephemeral terminal of its own in the box.
////
//// A schedule first runs at the next time its cron expression matches. When the service was stopped at that time it runs
//// once when it starts again, runs that were missed are not made up.

import clockwork
import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/storage
import cloud/storage/data
import cloud/storage/data/box
import cloud/storage/data/schedules
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import gleam/dict
import gleam/erlang/process
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/order
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import gleam/time/duration
import gleam/time/timestamp.{type Timestamp}
import ogre/origin
import pog
import simplifile
import touch_grass/harness/computer
import touch_grass/policy
import unixfs/mfs

/// The module that configures a box.
pub const config = "/_box/config.eyg"

pub type Schedule {
  Schedule(name: String, cron: String)
}

/// The code of a run of the schedule.
pub fn code(schedule: Schedule) -> String {
  "let {schedules} = import \"."
  <> config
  <> "\"\nschedules."
  <> schedule.name
  <> ".run({})"
}

/// The schedules configured in the files at `root`, files without a configuration have none.
pub fn read(
  context: storage.Context,
  root: mfs.Entry,
) -> Result(List(Schedule), String) {
  let assert Ok(path) = mfs.path(config)
  case storage.run(context, mfs.read(root, path)) {
    Ok(Error(simplifile.Enoent)) -> Ok([])
    Ok(Error(reason)) -> Error(simplifile.describe_error(reason))
    Error(reason) -> Error(reason)
    Ok(Ok(_)) ->
      terminal.module(context, config, root)
      |> result.try(configured)
  }
}

fn configured(value) {
  let schedules = case value {
    v.Record(fields) -> dict.get(fields, "schedules")
    _ -> Error(Nil)
  }
  case schedules {
    Error(Nil) -> Ok([])
    Ok(v.Record(schedules)) ->
      dict.to_list(schedules)
      |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
      |> list.try_map(fn(entry) {
        case entry.1 {
          v.Record(schedule) ->
            case dict.get(schedule, "cron") {
              Ok(v.String(cron)) -> Ok(Schedule(entry.0, cron))
              _ -> Error("the schedule " <> entry.0 <> " has no cron")
            }
          _ -> Error("the schedule " <> entry.0 <> " is not a record")
        }
      })
    Ok(other) ->
      Error("schedules is not a record " <> simple_debug.inspect(other))
  }
}

/// The first time after `now` that the cron expression matches, on a whole minute.
pub fn next(cron: String, now: Timestamp) -> Result(Timestamp, String) {
  use schedule <- result.map(
    clockwork.from_string(cron)
    |> result.replace_error("invalid cron " <> cron),
  )
  let #(seconds, _) = timestamp.to_unix_seconds_and_nanoseconds(now)
  let minute = timestamp.from_unix_seconds(seconds - seconds % 60)
  clockwork.next_occurrence(schedule, minute, duration.seconds(0))
}

/// A run of a schedule of a box that is due.
pub type Run {
  Run(box: String, schedule: Schedule)
}

/// The schedules configured in the files at `root` of the box that are due at `now`.
/// Each due run is claimed, so it is returned once.
/// A schedule that is new or whose cron changed is set to run next at its cron.
pub fn due(
  context: storage.Context,
  box_id: String,
  root: mfs.Entry,
  now: Timestamp,
) -> Result(List(Run), String) {
  use schedules <- result.try(read(context, root))
  list.try_map(schedules, fn(schedule) {
    let Schedule(name:, cron:) = schedule
    use next <- result.try(
      next(cron, now)
      |> result.map_error(fn(reason) { name <> ": " <> reason }),
    )
    let next_run = seconds(next)
    use found <- result.try(
      storage.get_schedule(context, box_id, name)
      |> result.map_error(string.inspect),
    )
    case found {
      None -> {
        let added = schedules.Added(cron:, next_run:)
        use _ <- result.map(claimed(context, box_id, name, added, None))
        []
      }
      Some(schedules.Schedule(next_run: due, seq:, ..) as found) -> {
        let changed = found.cron != cron
        let is_due =
          timestamp.compare(timestamp.from_unix_seconds(due), now) != order.Gt
        case changed || is_due {
          False -> Ok([])
          True -> {
            // The run is claimed by moving the next run forward, of processes claiming it at the same time only one does.
            let claim = schedules.Claimed(cron:, next_run:)
            use claimed <- result.map(claimed(
              context,
              box_id,
              name,
              claim,
              Some(seq),
            ))
            case claimed, changed {
              True, False -> [Run(box_id, schedule)]
              _, _ -> []
            }
          }
        }
      }
    }
  })
  |> result.map(list.flatten)
}

// Whether the event was recorded, of processes recording it at the same time the first wins and the others conflict.
fn claimed(context: storage.Context, box_id, name, event, previous) {
  let storage.Context(conn:, organisation:, ..) = context
  case
    data.append_schedule_event(
      conn,
      organisation,
      event,
      box_id,
      name,
      previous,
    )
  {
    Ok(_) -> Ok(True)
    Error(reason) ->
      case data.is_conflict(reason) {
        True -> Ok(False)
        False -> Error(string.inspect(reason))
      }
  }
}

// Times are whole seconds.
fn seconds(time: Timestamp) {
  let #(seconds, _) = timestamp.to_unix_seconds_and_nanoseconds(time)
  seconds
}

/// Submit the runs of the schedules of every named box, in every organisation, that are due at `now`,
/// each to a terminal of its own. `in` is the storage of an organisation.
pub fn tick(
  conn: pog.Connection,
  in: fn(String) -> storage.Context,
  hub: origin.Origin,
  terminals: ephemeral.Registry,
  now: Timestamp,
) -> Nil {
  case data.all_named_boxes(conn) {
    Ok(boxes) ->
      list.each(boxes, fn(named: box.Box) {
        let context = in(named.organisation)
        let found = case named.root {
          // A box with no files has no schedules.
          None -> Ok([])
          Some(root) ->
            case storage.run(context, mfs.get(root)) {
              Ok(root) -> due(context, named.id, root, now)
              Error(reason) -> Error(reason)
            }
        }
        case found {
          Ok(runs) -> list.each(runs, run(context, hub, terminals, _))
          Error(reason) ->
            io.println_error("schedules of " <> named.id <> ": " <> reason)
        }
      })
    Error(reason) -> io.println_error("schedules: " <> string.inspect(reason))
  }
}

// What the run returns is in its terminal, until the terminal stops after being idle.
fn run(context: storage.Context, hub, terminals, run: Run) {
  let submitted = {
    let policy = policy.unrestricted(computer.effects())
    use id <- result.try(ephemeral.attach(
      terminals,
      run.box,
      context,
      hub,
      policy,
    ))
    let code = code(run.schedule)
    ephemeral.submit_code(terminals, context.organisation, id, 0, code)
  }
  case submitted {
    Ok(_) -> Nil
    Error(reason) ->
      io.println_error(
        "schedule " <> run.schedule.name <> ": " <> string.inspect(reason),
      )
  }
}

pub opaque type Message {
  Tick
}

/// Check the schedules of every named box each minute.
pub fn start(
  conn: pog.Connection,
  in: fn(String) -> storage.Context,
  hub: origin.Origin,
  terminals: ephemeral.Registry,
) -> Result(actor.Started(process.Subject(Message)), actor.StartError) {
  actor.new_with_initialiser(1000, fn(subject) {
    process.send(subject, Tick)
    actor.initialised(subject) |> actor.returning(subject) |> Ok
  })
  |> actor.on_message(fn(subject, _tick) {
    tick(conn, in, hub, terminals, timestamp.system_time())
    process.send_after(subject, 60_000, Tick)
    actor.continue(subject)
  })
  |> actor.start
}

pub fn supervised(
  conn: pog.Connection,
  in: fn(String) -> storage.Context,
  hub: origin.Origin,
  terminals: ephemeral.Registry,
) -> supervision.ChildSpecification(process.Subject(Message)) {
  supervision.worker(fn() { start(conn, in, hub, terminals) })
}
