import cloud/access
import cloud/apex/api/client
import cloud/helpers
import cloud/identity
import gleam/option.{None}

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
  // TODO update and list revisions
}
