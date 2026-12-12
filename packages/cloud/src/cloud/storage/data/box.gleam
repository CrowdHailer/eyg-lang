import eyg/hub/schema
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option}
import multiformats/cid/v1
import pog

pub type Event {
  FilesystemUpdated(root: v1.Cid)
}

pub fn event_kind(event: Event) {
  case event {
    FilesystemUpdated(..) -> "filesystem_updated"
  }
}

pub fn event_to_json(event: Event) {
  case event {
    FilesystemUpdated(root:) -> filesystem_updated_to_json(root)
  }
}

fn filesystem_updated_to_json(root) {
  json.object([#("root", json.string(v1.to_string(root)))])
}

pub type Box {
  Box(
    organisation: String,
    id: String,
    name: Option(String),
    // If a box is named but with no file system events it will have a NULL seq
    seq: Option(Int),
    root: Option(v1.Cid),
  )
}

fn box_decoder() -> decode.Decoder(Box) {
  use organisation <- decode.field(0, decode.string)
  use id <- decode.field(1, decode.string)
  use name <- decode.field(2, decode.optional(decode.string))
  use seq <- decode.field(3, decode.optional(decode.int))
  use root <- decode.field(4, decode.optional(schema.cid_decoder()))
  decode.success(Box(organisation:, id:, name:, seq:, root:))
}

pub fn list_boxes(organisation) {
  "SELECT organisation, id, name, seq, root
FROM current_boxes
WHERE organisation = $1
ORDER BY latest_event_seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning(box_decoder())
}

pub fn get_box(organisation, box_id) {
  "SELECT organisation, id, name, seq, root
FROM current_boxes
WHERE organisation = $1
AND id = $2
ORDER BY latest_event_seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(box_decoder())
}

pub fn all_named_boxes() {
  "SELECT organisation, id, name, seq, root
FROM current_boxes
WHERE name IS NOT NULL"
  |> pog.query
  |> pog.returning(box_decoder())
}

pub type Revision {
  Revision(seq: Int, root: v1.Cid)
}

fn revision_decoder() -> decode.Decoder(Revision) {
  use seq <- decode.field(0, decode.int)
  use root <- decode.field(1, schema.cid_decoder())
  decode.success(Revision(seq:, root:))
}

const filesystem_revisions =
  "SELECT seq, payload ->> 'root'
FROM organisation_events
WHERE organisation = $1
AND entity_type = 'box'
AND entity_id = $2
AND kind = 'filesystem_updated'
AND payload ->> 'root' IS NOT NULL"

pub fn get_box_revisions(organisation, box_id) {
  pog.query(filesystem_revisions <> " ORDER BY seq DESC")
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(revision_decoder())
}

pub fn get_box_revision(organisation, box_id, seq) {
  pog.query(filesystem_revisions <> " AND seq = $3")
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.parameter(pog.int(seq))
  |> pog.returning(revision_decoder())
}
