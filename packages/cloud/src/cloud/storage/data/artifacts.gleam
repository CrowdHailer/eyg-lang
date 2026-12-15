//// Artifacts are directories of a box published to a public endpoint.
//// An artifact's id is unique across organisations, it is how the endpoint finds it.

import gleam/dynamic/decode
import gleam/json
import pog
import unixfs/mfs

pub type Event {
  /// The directory at `path` of the box is served at the id of the artifact.
  Published(box_id: String, path: List(mfs.Segment))
  Unpublished
}

pub fn event_kind(event: Event) -> String {
  case event {
    Published(..) -> "published"
    Unpublished -> "unpublished"
  }
}

pub fn event_to_json(event: Event) -> json.Json {
  case event {
    Published(box_id:, path:) ->
      json.object([
        #("box_id", json.string(box_id)),
        #("path", json.string(mfs.path_to_string(path))),
      ])
    Unpublished -> json.object([])
  }
}

/// A published artifact, after its event `seq`.
pub type Artifact {
  Artifact(
    organisation: String,
    id: String,
    box_id: String,
    path: List(mfs.Segment),
    seq: Int,
  )
}

fn artifact_decoder() {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use box_id <- decode.field(2, decode.string)
  use path <- decode.field(3, mfs.unixfs_path_decoder())
  use seq <- decode.field(4, decode.int)
  decode.success(Artifact(organisation:, id:, box_id:, path:, seq:))
}

// Filter by kind and box only after selecting the last event, so revocations and moves win.
fn latest_published(stream_filter: String) -> String {
  "SELECT organisation, entity_id, payload->>'box_id', payload->>'path', seq
  FROM (
    SELECT DISTINCT ON (entity_id) organisation, entity_id, kind, payload, seq
    FROM organisation_events
    WHERE entity_type = 'artifact' AND " <> stream_filter <> "
    ORDER BY entity_id, seq DESC
  ) latest
  WHERE kind = 'published'"
}

pub fn published(artifact_id: String) -> pog.Query(Artifact) {
  latest_published("entity_id = $1")
  |> pog.query
  |> pog.parameter(pog.text(artifact_id))
  |> pog.returning(artifact_decoder())
}

/// The published artifacts of a box, the most recently published first, each with its path.
pub fn for_box(organisation: String, box_id: String) -> pog.Query(Artifact) {
  let sql =
    latest_published("organisation = $1")
    <> " AND payload->>'box_id' = $2 ORDER BY seq DESC"
  pog.query(sql)
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(artifact_decoder())
}
