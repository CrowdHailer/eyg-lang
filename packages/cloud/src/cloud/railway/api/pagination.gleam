//// Relay cursor pagination, a connection's `pageInfo { hasNextPage endCursor }`
//// is passed back as the `after` argument for the next page.

import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option, None, Some}
import midas/continuation.{type Continuation as K}

pub type Page(a) {
  Page(data: a, next_cursor: Option(String))
}

/// The fields to select on a connection for `decoder` to read.
pub const page_info = "pageInfo { hasNextPage endCursor }"

/// Decode the nodes of a connection and the cursor for the next page.
pub fn decoder(node: decode.Decoder(a)) -> decode.Decoder(Page(List(a))) {
  use nodes <- decode.field("edges", decode.list(decode.at(["node"], node)))
  use has_next_page <- decode.subfield(["pageInfo", "hasNextPage"], decode.bool)
  use end_cursor <- decode.subfield(
    ["pageInfo", "endCursor"],
    decode.optional(decode.string),
  )
  let next_cursor = case has_next_page {
    True -> end_cursor
    False -> None
  }
  decode.success(Page(nodes, next_cursor))
}

/// Fetch every page payload in order, stopping when there is no next cursor.
pub fn fetch_all(
  fetch_page: fn(Option(String)) -> K(t, Result(Page(a), error)),
) -> K(t, Result(List(a), error)) {
  fetch_pages(fetch_page, None, [])
}

fn fetch_pages(
  fetch_page: fn(Option(String)) -> K(t, Result(Page(a), error)),
  cursor: Option(String),
  acc: List(a),
) -> K(t, Result(List(a), error)) {
  use page <- continuation.try_then(fetch_page(cursor))
  let acc = [page.data, ..acc]
  case page.next_cursor {
    None | Some("") -> continuation.done(list.reverse(acc))
    cursor -> fetch_pages(fetch_page, cursor, acc)
  }
}
