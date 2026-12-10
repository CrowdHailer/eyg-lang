//// Artifacts are files of a box read by the root of the box's files, `/artifacts/:box/:root/*path`,
//// such as a web page written by a terminal. A root never changes, so a page links to the files beside it.
//// They are written by terminals and so are not trusted. Each is a sandbox with its own origin,
//// its scripts run but cannot use the API, which needs a token they do not have.

import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/storage
import gleam/bytes_tree
import gleam/http/response
import gleam/list
import gleam/result
import gleam/string
import howdy/content
import multiformats/cid/v1
import unixfs/mfs

pub fn read(box: String, root: String, path: String, context: context.Context) {
  let file = {
    use #(root, _) <- result.try(
      v1.from_string(root) |> result.replace_error(Nil),
    )
    // The blocks of a box are in the part of the bucket of its organisation.
    use organisation <- result.try(
      compute.box_organisation(context.conn, box) |> result.replace_error(Nil),
    )
    let path = string.split(path, "/") |> list.filter(fn(part) { part != "" })
    storage.run(context.storage(context, organisation), mfs.read(root, path))
    |> result.replace_error(Nil)
  }
  case file {
    Ok(Ok(bytes)) ->
      response.new(200)
      |> response.set_body(content.Bytes(bytes_tree.from_bit_array(bytes)))
      |> response.set_header("content-type", content_type(path))
      |> response.set_header("content-security-policy", "sandbox allow-scripts")
      |> response.set_header("x-content-type-options", "nosniff")
      // A root never changes.
      |> response.set_header(
        "cache-control",
        "private, max-age=31536000, immutable",
      )
    _ -> server.status(404)
  }
}

/// Files a browser shows as a page or image, other files are shown as text.
pub fn content_type(path: String) -> String {
  let extension = case string.split(path, ".") |> list.reverse {
    [extension, _, ..] -> string.lowercase(extension)
    _ -> ""
  }
  case extension {
    "html" | "htm" -> "text/html; charset=utf-8"
    "svg" -> "image/svg+xml"
    "png" -> "image/png"
    "jpg" | "jpeg" -> "image/jpeg"
    "gif" -> "image/gif"
    "webp" -> "image/webp"
    "css" -> "text/css; charset=utf-8"
    "js" | "mjs" -> "text/javascript; charset=utf-8"
    "json" -> "application/json"
    _ -> "text/plain; charset=utf-8"
  }
}
