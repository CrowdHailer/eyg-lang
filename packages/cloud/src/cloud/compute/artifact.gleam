//// Resolve paths relative to the directory a box has published.

import gleam/list
import gleam/result
import gleam/string
import unixfs/mfs

/// Scripts and SVG need different handling when opened as documents.
pub type File {
  Page(BitArray)
  Script(BitArray)
  Svg(BitArray)
  Asset(media_type: String, bytes: BitArray)
}

pub fn file(path: List(mfs.Segment), bytes: BitArray) {
  let name =
    list.last(path) |> result.map(mfs.segment_to_string) |> result.unwrap("")
  let extension = case string.split(name, ".") |> list.reverse {
    [extension, _, ..] -> string.lowercase(extension)
    _ -> "html"
  }
  case extension {
    "html" | "htm" -> Page(bytes)
    "svg" -> Svg(bytes)
    "js" | "mjs" -> Script(bytes)
    "png" -> Asset("image/png", bytes)
    "jpg" | "jpeg" -> Asset("image/jpeg", bytes)
    "gif" -> Asset("image/gif", bytes)
    "webp" -> Asset("image/webp", bytes)
    "css" -> Asset("text/css; charset=utf-8", bytes)
    "json" -> Asset("application/json", bytes)
    _ -> Asset("text/plain; charset=utf-8", bytes)
  }
}
