//// Boxes, their files and the secrets of the organisation, through the API.

import cloud/apex/api
import cloud/compute.{type Context}
import cloud/compute/box
import cloud/storage
import cloud/storage/data
import gleam/bytes_tree
import gleam/dynamic/decode
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import howdy/content
import howdy/controller
import multiformats/cid/v1
import touch_grass/file_system/read_directory

/// `{"name": name, "version": version}` makes a named box, `version` is the version of the names `list` returned.
/// `"from": id` starts the box from the latest files of another box, or `"from": {"id": id, "sequence": n}` from a revision.
pub fn create(ctx: controller.Context, context: storage.Context) {
  use body <- api.read_json(ctx)
  let decoder = {
    use name <- decode.field("name", decode.string)
    use version <- decode.optional_field(
      "version",
      None,
      decode.optional(decode.int),
    )
    use from <- decode.optional_field(
      "from",
      None,
      decode.one_of(decode.map(decode.string, fn(id) { Some(#(id, None)) }), [
        {
          use id <- decode.field("id", decode.string)
          use sequence <- decode.field("sequence", decode.int)
          decode.success(Some(#(id, Some(sequence))))
        },
      ]),
    )
    decode.success(#(name, version, from))
  }
  case decode.run(body, decoder) {
    Error(_) ->
      api.reason(
        400,
        "Expected a name, the version of the names and an optional box to start from",
      )
    Ok(#(name, version, from)) -> {
      use row <- api.try(case from {
        None -> compute.create_named_box(context, name, version)
        Some(#(id, Some(sequence))) ->
          compute.clone_box(
            context,
            compute.Pointer(id, sequence),
            name,
            version,
          )
        Some(#(id, None)) -> {
          use box <- result.try(compute.get_box(context, id))
          compute.clone_box(context, box.pointer, name, version)
        }
      })
      use box <- api.try(compute.named_box(context, row))
      // The names have changed, the next name is added after this one.
      json.object([#("version", json.int(row.seq)), ..fields(box)])
      |> api.json(201)
    }
  }
}

/// The named boxes of the organisation, most recently changed first, and the version of their names a new box is named after.
/// A box without a name, such as one a terminal was started in, is only reached by its id.
pub fn list(context: storage.Context) {
  use boxes <- api.try(
    compute.list_boxes(context) |> result.map_error(box.query_failed),
  )
  let boxes = list.filter(boxes, fn(box) { option.is_some(box.name) })
  use version <- api.try(compute.names_version(context))
  json.object([
    #("boxes", json.array(boxes, listed)),
    #("version", json.nullable(version, json.int)),
  ])
  |> api.json(200)
}

// A box with no files has no root, its files are empty.
fn listed(box: data.Box) {
  let root = option.lazy_unwrap(box.root, fn() { v1.to_string(box.empty()) })
  json.object([
    #("id", json.string(box.id)),
    #("name", json.nullable(box.name, json.string)),
    #("sequence", json.int(option.unwrap(box.seq, 0))),
    #("root", json.string(root)),
  ])
}

pub fn get(id, context: storage.Context) {
  use box <- api.try(compute.get_box(context, id))
  api.json(encode(box), 200)
}

/// A directory is listed, a file is returned as it was written.
/// `?sequence=n` reads the revision `n`, otherwise the latest.
pub fn read(ctx: controller.Context, id, path, context: storage.Context) {
  use ref <- pointer(ctx, id, context)
  use #(box, node) <- api.try(compute.read(context, ref, path))
  case node {
    compute.Directory(entries) ->
      json.object([
        #("sequence", json.int(ref.sequence)),
        #("root", json.string(v1.to_string(box.root))),
        #(
          "entries",
          json.array(entries, fn(entry) {
            let #(name, metadata) = entry
            json.object([
              #("name", json.string(name)),
              ..case metadata {
                read_directory.Directory -> [
                  #("type", json.string("directory")),
                ]
                read_directory.File(size) -> [
                  #("type", json.string("file")),
                  #("size", json.int(size)),
                ]
              }
            ])
          }),
        ),
      ])
      |> api.json(200)
    compute.File(bytes) ->
      response.new(200)
      |> response.set_header("content-type", "application/octet-stream")
      |> response.set_header("x-sequence", int.to_string(ref.sequence))
      |> response.set_body(content.Bytes(bytes_tree.from_bit_array(bytes)))
  }
}

/// The body is the contents of the file, missing directories are created.
/// `?sequence=n` makes the change to the revision `n`, it conflicts if the file changed since.
pub fn write(ctx: controller.Context, id, path, context: Context) {
  use bytes <- api.read_bits(ctx)
  use ref <- pointer(ctx, id, context.storage)
  use box <- api.try(compute.write_file(context, ref, path, bytes))
  api.json(encode(box), 200)
}

pub fn delete(ctx: controller.Context, id, path, context: Context) {
  use ref <- pointer(ctx, id, context.storage)
  use box <- api.try(compute.delete_file(context, ref, path))
  api.json(encode(box), 200)
}

// The revision in the query, or the latest.
fn pointer(ctx: controller.Context, id, context: storage.Context, then) {
  let sequence =
    request.get_query(ctx.request)
    |> result.unwrap([])
    |> list.key_find("sequence")
    |> result.try(int.parse)
  case sequence {
    Ok(sequence) -> then(compute.Pointer(id, sequence))
    Error(Nil) -> {
      use box <- api.try(compute.get_box(context, id))
      then(box.pointer)
    }
  }
}

/// The names of the organisation's secrets, their values are never returned.
pub fn secrets(context: storage.Context) {
  use names <- api.try(compute.secret_names(context))
  api.json(json.array(names, json.string), 200)
}

/// The request body is the value of the secret.
pub fn set_secret(ctx: controller.Context, name, context: storage.Context) {
  use value <- api.read_text(ctx)
  use Nil <- api.try(compute.set_secret(context, name, value))
  api.status(204)
}

pub fn delete_secret(name, context: storage.Context) {
  use Nil <- api.try(compute.delete_secret(context, name))
  api.status(204)
}

pub fn encode(box: compute.Box) {
  json.object(fields(box))
}

fn fields(box: compute.Box) {
  [
    #("id", json.string(box.pointer.id)),
    #("name", json.nullable(box.name, json.string)),
    #("sequence", json.int(box.pointer.sequence)),
    #("root", json.string(v1.to_string(box.root))),
  ]
}
