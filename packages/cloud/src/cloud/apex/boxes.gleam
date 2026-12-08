import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/storage
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/string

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
