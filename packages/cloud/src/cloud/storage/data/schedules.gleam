//// The schedules of a box, read from its configuration.
//// Each is an entity of its own, its events record when it runs next.

import gleam/dynamic/decode
import gleam/json
import pog

/// The id of the schedule of a box with the name.
pub fn id(box_id: String, name: String) -> String {
  box_id <> "/" <> name
}

/// The next run is in seconds since the Unix epoch.
pub type Event {
  /// The schedule was seen in the configuration of its box.
  Added(cron: String, next_run: Int)
  /// A run of the schedule is claimed by moving its next run forward.
  Claimed(cron: String, next_run: Int)
}

pub fn event_kind(event: Event) -> String {
  case event {
    Added(..) -> "added"
    Claimed(..) -> "claimed"
  }
}

pub fn event_to_json(event: Event) -> json.Json {
  json.object([
    #("cron", json.string(event.cron)),
    #("next_run", json.int(event.next_run)),
  ])
}

/// A schedule after its event `seq`, the next run is in seconds since the Unix epoch.
pub type Schedule {
  Schedule(cron: String, next_run: Int, seq: Int)
}

pub fn latest(organisation: String, id: String) -> pog.Query(Schedule) {
  "SELECT payload->>'cron', (payload->>'next_run')::BIGINT, seq
FROM organisation_events
WHERE organisation = $1 AND entity_type = 'schedule' AND entity_id = $2
ORDER BY seq DESC LIMIT 1"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(id))
  |> pog.returning({
    use cron <- decode.field(0, decode.string)
    use next_run <- decode.field(1, decode.int)
    use seq <- decode.field(2, decode.int)
    decode.success(Schedule(cron:, next_run:, seq:))
  })
}
