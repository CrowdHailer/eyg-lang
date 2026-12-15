import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/artifact_view
import cloud/apex/context
import cloud/compute
import cloud/storage
import cloud/storage/data
import gleam/http/request
import gleam/string
import unixfs/mfs

/// Publish a directory of the box.
pub fn publish(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = storage.new(context.conn, organisation, context.bucket)
  use schema.PublishArtifact(path:) <- server.read_json(
    request,
    schema.publish_artifact_decoder(),
  )
  case compute.publish_artifact(storage, box, path) {
    Ok(artifact) -> server.json(schema.artifact_to_json(artifact), 201)
    Error(error) -> server.box_error(error, "Box not found")
  }
}

/// The artifacts published from the box, the most recent first.
pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  case data.box_artifacts(context.conn, organisation, box) {
    Ok(items) -> {
      server.json(schema.artifacts_to_json(schema.Artifacts(items)), 200)
    }
    Error(error) -> server.reason(500, string.inspect(error))
  }
}

/// Stop serving the artifact.
pub fn unpublish(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = storage.new(context.conn, organisation, context.bucket)
  case compute.unpublish_artifact(storage, id) {
    Ok(Nil) -> server.status(204)
    Error(error) -> server.box_error(error, "Artifact not found")
  }
}

/// This endpoint is unauthenticated so there is no storage.Context which would include an organisation
pub fn view(
  request: request.Request(_),
  id: String,
  path: List(mfs.Segment),
  context: context.Context,
) {
  case compute.view_artifact(context.conn, context.bucket, id, path) {
    Ok(file) -> artifact_view.render(request, file)
    Error(_) -> server.status(404)
  }
}
