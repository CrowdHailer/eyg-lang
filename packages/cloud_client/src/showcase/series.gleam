//// Sends each light design to the module that draws it.

import gleam/option.{type Option, None}
import showcase/agency
import showcase/design
import showcase/forever
import showcase/model.{type Model}
import showcase/rewind
import showcase/slip
import showcase/switchboard
import showcase/ui.{type Frame}

pub fn home(frame: Frame, x, y, w, h, model: Model) -> Frame {
  case frame.design.login {
    design.Clipboard -> agency.home(frame, x, y, w, h, model)
    design.Signature -> slip.home(frame, x, y, w, h, model)
    design.Dropdown -> switchboard.home(frame, x, y, w, h, model)
    design.Aside -> rewind.home(frame, x, y, w, h, model)
    design.Handle -> forever.home(frame, x, y, w, h, model)
    _ -> frame
  }
}

pub fn page(frame: Frame, x, y, w, h, model: Model) -> Frame {
  case model.page {
    model.Inspect -> agency.page(frame, x, y, w, h, model)
    model.Approvals -> slip.approvals(frame, x, y, w, h, model)
    model.Records -> slip.records(frame, x, y, w, h, model)
    model.Policy -> switchboard.policy(frame, x, y, w, h, model)
    model.Timeline -> rewind.timeline(frame, x, y, w, h, model)
    model.Package -> forever.package(frame, x, y, w, h, model)
    _ -> frame
  }
}

pub fn dropdown(frame: Frame, model: Model) -> Frame {
  switchboard.dropdown(frame, model)
}

/// Keys a design's pages take before the keys that move between pages.
pub fn key(
  login: design.Login,
  model: Model,
  key: String,
) -> Option(model.Action) {
  case login {
    design.Clipboard -> agency.key(model, key)
    design.Signature -> slip.key(model, key)
    design.Aside -> rewind.key(model, key)
    design.Handle -> forever.key(model, key)
    _ -> None
  }
}

pub fn page_keys(
  login: design.Login,
  page: model.Page,
) -> List(#(String, String)) {
  case login {
    design.Clipboard -> agency.page_keys(page)
    design.Signature -> slip.page_keys(page)
    design.Aside -> rewind.page_keys(page)
    design.Handle -> forever.page_keys(page)
    _ -> []
  }
}
