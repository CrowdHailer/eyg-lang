import cloud/access
import cloud/apex/api/client
import cloud/helpers
import cloud/identity
import gleam/http/response
import gleam/option.{None}
import ogre/operation
import unixfs/mfs

pub fn dotted_directory_serves_its_html_index_test() {
  let context = helpers.apex_context()
  let identity.Session(owner, token) = helpers.user(context.conn)
  let org = helpers.organisation("test")
  assert Ok(Nil) == access.create_organisation(context.conn, org, owner)

  let assert Ok(box) =
    client.create_box_operation(token, "docs")
    |> helpers.dispatch(context)
    |> client.create_box_response

  let assert Ok(path) = mfs.path("site/docs.v1/index.html")
  let assert Ok(_) =
    client.write_file_operation(token, box.id, None, path, <<"<h1>Docs</h1>">>)
    |> helpers.dispatch(context)
    |> client.write_file_response

  let assert Ok(directory) = mfs.path("site")
  let assert Ok(artifact) =
    client.publish_artifact_operation(token, box.id, directory)
    |> helpers.dispatch(context)
    |> client.publish_artifact_response

  let served =
    operation.get("/artifacts/" <> artifact.id <> "/docs.v1/")
    |> helpers.dispatch(context)
  assert 200 == served.status
  assert Ok("text/html; charset=utf-8")
    == response.get_header(served, "content-type")
}
