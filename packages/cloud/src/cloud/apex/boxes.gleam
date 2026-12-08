import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/storage
import cloud/storage/data
import gleam/bool
import gleam/bytes_tree
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import howdy/content
import multiformats/cid/v1
import pog
import simplifile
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
    Ok(id) ->
      server.json(
        schema.named_box_to_json(schema.NamedBox(
          id:,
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
  case root_cid(cid) {
    Ok(root) ->
      case storage.run(context, mfs.read_entry(root, path)) {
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
    Error(Nil) -> server.reason(400, "Invalid filesystem root CID")
  }
}

fn root_cid(cid: String) -> Result(v1.Cid, Nil) {
  case v1.from_string(cid) {
    Ok(#(root, <<>>)) if root.content_type == unixfs.dag_pb_code -> Ok(root)
    _ -> Error(Nil)
  }
}

pub fn write_file(request, box_id, previous, path, context) {
  use organisation <- server.authorize(request, context)

  use <- bool.guard(
    path == []
      // TODO use unixfs checking
      || list.any(path, fn(part) { part == "" || part == "." || part == ".." }),
    server.reason(400, "Expected a file path"),
  )
  let context = storage.new(context.conn, organisation, context.bucket)
  case storage.get_box(context, box_id) {
    // Need to replace this with three way writes Test by reusing a seq for write file
    Ok(Some(box)) if box.seq == previous -> {
      use bytes <- server.read_body(request)
      case write_effect(box, path, bytes) {
        Ok(effect) ->
          case storage.run(context, effect) {
            Ok(Ok(root)) -> record_revision(context, box_id, previous, root)
            Ok(Error(reason)) ->
              server.reason(409, simplifile.describe_error(reason))
            Error(reason) -> server.reason(500, reason)
          }
        Error(Nil) -> server.reason(500, "Invalid stored filesystem root")
      }
    }
    Ok(Some(_)) -> server.reason(409, "Box already has a filesystem revision")
    Ok(None) -> server.reason(404, "Box not found")
    Error(reason) -> server.reason(500, string.inspect(reason))
  }
}

// TODO I think this should be replaced with make directory_all
fn write_effect(box: data.Box, path, bytes) {
  let base = case box.root {
    None if box.seq == None -> Ok(mfs.Done(mfs.Directory([])))
    Some(cid) -> root_cid(cid) |> result.map(mfs.Get(_, mfs.Done))
    None -> Error(Nil)
  }
  use base <- result.map(base)
  use entry <- mfs.then(base)
  let parents = list.take(path, list.length(path) - 1)
  use entry <- mfs.then(mfs.make_directory_all(Some(entry), parents))
  use entry <- mfs.try(entry)
  use entry <- mfs.then(mfs.write(Some(entry), path, bytes))
  use entry <- mfs.try(entry)
  use stored <- mfs.Put(entry)
  mfs.Done(Ok(stored.cid))
}

pub fn delete(request, box_id, previous, path, context) {
  use organisation <- server.authorize(request, context)
  let context = storage.new(context.conn, organisation, context.bucket)
  let revisions =
    storage.get_box_revisions(context, box_id) |> result.unwrap([])
  case previous {
    Some(previous) ->
      case list.find(revisions, fn(r) { r.seq == previous }) {
        Ok(root) -> {
          case root_cid(root.root) {
            Ok(cid) -> {
              let result =
                storage.run(context, {
                  use root <- mfs.Get(cid)
                  use entry <- mfs.then(mfs.delete(Some(root), path))
                  use entry <- mfs.try(entry)
                  use stored <- mfs.Put(entry)
                  mfs.Done(Ok(stored.cid))
                })
              case result {
                Ok(Ok(cid)) -> {
                  // TODO merge
                  record_revision(context, box_id, Some(previous), cid)
                }
                Ok(Error(reason)) ->
                  server.reason(
                    422,
                    "could not delete file: "
                      <> simplifile.describe_error(reason),
                  )
                Error(reason) ->
                  server.reason(500, "failed to access blobs: " <> reason)
              }
            }
            Error(Nil) -> server.reason(500, "Invalid internal reference")
          }
        }
        Error(Nil) -> server.reason(422, "Invalid sequence")
      }
    None -> server.reason(422, "No history")
  }
}

fn record_revision(context, box_id, previous, root) {
  case storage.update_filesystem(context, box_id, previous, root) {
    Ok(event) ->
      server.json(
        schema.revision_to_json(data.Revision(event.seq, v1.to_string(root))),
        201,
      )
    Error(pog.ConstraintViolated(constraint: "entity_version_conflict", ..)) ->
      server.reason(409, "Box already has a filesystem revision")
    Error(reason) -> server.reason(500, string.inspect(reason))
  }
}
