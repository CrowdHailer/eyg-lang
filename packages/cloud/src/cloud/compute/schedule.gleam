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
//// Each schedule runs as a turn in its own terminal in the box, which is made the first time the schedule is seen.
//// Its history is in that terminal, and a turn that stopped part way is finished before the next one.
////
//// A schedule first runs at the next time its cron expression matches. When the service was stopped at that time it runs
//// once when it starts again, runs that were missed are not made up.
//// Unnamed boxes have no schedules, they are copies and would run their box's schedules again.

import clockwork
import cloud/compute/context.{type Context, type Revision, Revision, state}
import cloud/compute/execute
import cloud/compute/terminal
import cloud/service.{type System}
import cloud/storage
import cloud/storage/data
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import gleam/dict
import gleam/erlang/process
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/order
import gleam/otp/actor
import gleam/result
import gleam/string
import gleam/time/duration
import gleam/time/timestamp.{type Timestamp}
import multiformats/cid/v1
import simplifile
import unixfs/mfs

/// The module that configures a box.
pub const config = "/_box/config.eyg"

pub type Schedule {
  Schedule(name: String, cron: String)
}

/// The code of a turn that runs the schedule.
pub fn code(schedule: Schedule) -> String {
  "let {schedules} = import \"."
  <> config
  <> "\"\nschedules."
  <> schedule.name
  <> ".run({})"
}

/// The schedules configured in the box at `root`, a box without a configuration has none.
pub fn read(context: Context, root: v1.Cid) -> Result(List(Schedule), String) {
  let state = state(context, dict.new())
  let path = string.split(config, "/") |> list.drop(1)
  case execute.files(mfs.read(root, path), state) {
    Ok(Error(simplifile.Enoent)) -> Ok([])
    Ok(Error(reason)) -> Error(simplifile.describe_error(reason))
    Error(reason) -> Error(reason)
    Ok(Ok(_)) -> {
      let #(value, _state) = execute.module(config, state, root)
      result.try(value, configured)
    }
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

/// A schedule of a box that is due, and the terminal it runs in.
pub type Run {
  Run(box: String, schedule: Schedule, terminal: String)
}

/// The schedules of the box that are due at `now`. Each due run is claimed, so it is returned once.
/// A schedule that is new or whose cron changed is set to run next at its cron.
pub fn due(
  context: Context,
  box: Revision,
  now: Timestamp,
) -> Result(List(Run), String) {
  use schedules <- result.try(read(context, box.root))
  list.try_map(schedules, fn(schedule) {
    use next <- result.try(
      next(schedule.cron, now)
      |> result.map_error(fn(reason) { schedule.name <> ": " <> reason }),
    )
    use found <- result.try(
      storage.get_schedule(context.storage, box.id, schedule.name)
      |> result.map_error(string.inspect),
    )
    case found {
      None -> {
        use started <- result.try(
          terminal.create(
            context.storage,
            box.id,
            terminal.Scheduled(schedule.name),
          )
          |> result.map_error(string.inspect),
        )
        let added =
          data.ScheduleAdded(
            box_id: box.id,
            name: schedule.name,
            cron: schedule.cron,
            terminal_id: started.id,
            next_run: seconds(next),
          )
        use _ <- result.map(claimed(context, added, None))
        []
      }
      Some(data.Schedule(cron:, terminal:, next_run:, seq:)) -> {
        let changed = cron != schedule.cron
        let is_due =
          timestamp.compare(timestamp.from_unix_seconds(next_run), now)
          != order.Gt
        case changed || is_due {
          False -> Ok([])
          True -> {
            // The run is claimed by moving the next run forward, of processes claiming it at the same time only one does.
            let claim =
              data.ScheduleClaimed(
                box_id: box.id,
                name: schedule.name,
                cron: schedule.cron,
                terminal_id: terminal,
                next_run: seconds(next),
              )
            use claimed <- result.map(claimed(context, claim, Some(seq)))
            case claimed, changed {
              True, False -> [Run(box.id, schedule, terminal)]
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
fn claimed(context: Context, event, previous) {
  case storage.append_event(context.storage, event, previous) {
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

/// Run the schedules of every named box, in every organisation, that are due at `now`, each in a process of its own.
pub fn tick(system: System, now: Timestamp) -> Nil {
  case storage.all_named_boxes(system.conn) {
    Ok(boxes) ->
      list.each(boxes, fn(named) {
        let context = service.compute(system, named.organisation)
        let found = case named.root {
          // A box with no files has no schedules.
          None -> Ok([])
          Some(root) ->
            case v1.from_string(root) {
              Ok(#(root, _)) -> {
                let sequence = option.unwrap(named.seq, 0)
                Revision(id: named.id, name: named.name, sequence:, root:)
                |> due(context, _, now)
              }
              Error(_) -> Error("the root is not a CID")
            }
        }
        case found {
          Ok(runs) -> list.each(runs, run(context, _))
          Error(reason) ->
            io.println_error("schedules of " <> named.id <> ": " <> reason)
        }
      })
    Error(reason) -> io.println_error("schedules: " <> string.inspect(reason))
  }
}

fn run(context: Context, run: Run) {
  process.spawn_unlinked(fn() {
    let outcome = {
      use found <- result.try(terminal.find(context.storage, run.terminal))
      terminal.send(context, found, terminal.Code(code(run.schedule)))
    }
    case outcome {
      Ok(_) -> Nil
      Error(reason) ->
        io.println_error(
          "schedule "
          <> run.schedule.name
          <> " failed: "
          <> string.inspect(reason),
        )
    }
  })
}

pub opaque type Message {
  Tick
}

/// Check the schedules of every named box each minute.
pub fn start(system: System) {
  actor.new_with_initialiser(1000, fn(subject) {
    process.send(subject, Tick)
    actor.initialised(subject) |> actor.returning(subject) |> Ok
  })
  |> actor.on_message(fn(subject, _tick) {
    tick(system, timestamp.system_time())
    process.send_after(subject, 60_000, Tick)
    actor.continue(subject)
  })
  |> actor.start
}
