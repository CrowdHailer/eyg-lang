import cloud/access
import cloud/apex/api/client
import cloud/file_system
import cloud/helpers
import cloud/identity
import cloud/storage
import gleam/option.{None}
import multiformats/cid/v1

// Create and update box
// no revisions for named
// post/ revision

pub fn create_box_list_revisions_test() {
  let context = helpers.apex_context()
  let identity.Session(owner, token) = helpers.user(context.conn)
  let org = helpers.organisation("test")
  assert Ok(Nil) == access.create_organisation(context.conn, org, owner)

  let response =
    client.create_box_operation(token, "default")
    |> helpers.dispatch(context)

  let assert Ok(box) = client.create_box_response(response)
  assert "default" == box.name
  assert None == box.seq
  assert None == box.root

  let response =
    client.box_revisions_operation(token, box.id)
    |> helpers.dispatch(context)

  let assert Ok(revisions) = client.box_revisions_response(response)
  assert [] == revisions.revisions

  let box_context = storage.new(context.conn, org, context.bucket)
  let assert Ok(root) = storage.run(box_context, file_system.empty())
  let assert Ok(stored) =
    storage.update_filesystem(box_context, box.id, None, root)

  let response =
    client.box_revisions_operation(token, box.id)
    |> helpers.dispatch(context)

  let assert Ok(revisions) = client.box_revisions_response(response)
  let assert [revision] = revisions.revisions
  assert revision.seq == stored.seq
  assert revision.root == v1.to_string(root)
}
