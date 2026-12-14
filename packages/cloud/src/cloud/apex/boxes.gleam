import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/compute/box
import cloud/storage
import gleam/bytes_tree
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import howdy/content
import multiformats/cid/v1
import unixfs
import unixfs/mfs

pub fn list(request, context: context.Context) {
  // authorization picks active organisation
  use organisation <- server.authorize(request, context)
  let context = storage.new(context.conn, organisation, context.bucket)
  case compute.list_boxes(context) {
    Ok(boxes) ->
      server.json(
        schema.boxes_to_json(
          schema.Boxes(
            boxes: list.filter_map(boxes, fn(box) {
              case box.name {
                Some(name) ->
                  Ok(schema.NamedBox(
                    id: box.id,
                    name:,
                    seq: box.seq,
                    root: box.root,
                  ))
                None -> Error(Nil)
              }
            }),
          ),
        ),
        200,
      )
    Error(r) -> server.reason(500, string.inspect(r))
  }
}

pub fn create(request, context) {
  use organisation <- server.authorize(request, context)
  let context = storage.new(context.conn, organisation, context.bucket)
  use payload <- server.read_json(request, schema.create_box_decoder())
  case compute.create_named_box(context, payload.name) {
    Ok(box) ->
      server.json(
        schema.named_box_to_json(schema.NamedBox(
          id: box.id,
          name: payload.name,
          seq: None,
          root: None,
        )),
        201,
      )
    Error(r) -> server.reason(500, string.inspect(r))
  }
}

pub fn revisions(
  request: request.Request(_),
  box_id: String,
  context: context.Context,
) -> response.Response(_) {
  use organisation <- server.authorize(request, context)
  let context = storage.new(context.conn, organisation, context.bucket)
  case storage.get_box_revisions(context, box_id) {
    Ok(revisions) ->
      server.json(schema.revisions_to_json(schema.Revisions(revisions:)), 200)
    Error(r) -> server.reason(500, string.inspect(r))
  }
}

/// Return a file's bytes or a directory's UnixFS block from a snapshot.
pub fn get_entry(request, cid, path, context) {
  use organisation <- server.authorize(request, context)
  let context = storage.new(context.conn, organisation, context.bucket)
  case v1.from_string(cid) {
    Ok(#(root, <<>>)) if root.content_type == unixfs.dag_pb_code ->
      case
        storage.run(context, {
          use root <- mfs.then(mfs.get(root))
          mfs.read_entry(root, path)
        })
      {
        Ok(Ok(entry)) -> {
          let content_type = case entry {
            mfs.File(_) -> "application/octet-stream"
            mfs.Directory(_) -> "application/vnd.ipld.dag-pb"
          }
          let bytes = mfs.encode(entry) |> bytes_tree.from_bit_array
          response.new(200)
          |> response.set_header("content-type", content_type)
          |> response.set_body(content.Bytes(bytes))
        }
        Ok(Error(_)) | Error("not found") ->
          server.reason(404, "Entry not found")
        Error(reason) -> server.reason(500, reason)
      }
    _ -> server.reason(400, "Invalid filesystem root CID")
  }
}

pub fn write_file(request, ref, path, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let store = storage.new(context.conn, organisation, context.bucket)
  use bytes <- server.read_body(request)
  box_response(
    compute.edit_file(store, context.hub, ref, compute.write(_, path, bytes)),
  )
}

pub fn delete(request, ref, path, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let store = storage.new(context.conn, organisation, context.bucket)
  box_response(compute.edit_file(store, context.hub, ref, mfs.delete(_, path)))
}

fn box_response(result) {
  case result {
    Ok(revision) -> server.json(schema.revision_to_json(revision), 201)
    Error(box.Missing) -> server.reason(404, "Box or revision not found")
    Error(box.Conflict) -> server.reason(409, "Filesystem changes conflict")
    Error(box.Outdated) -> server.reason(409, "Box is busy; retry the edit")
    Error(box.Invalid(errors)) -> server.reason(422, string.join(errors, "\n"))
    Error(box.Failed(reason)) -> server.reason(500, reason)
  }
}
