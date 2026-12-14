import gleam/json
import multiformats/cid/v1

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
