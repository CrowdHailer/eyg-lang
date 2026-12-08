import cloud/access
import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/helpers
import cloud/identity
import gleam/json
import gleam/option.{None}
import ogre/operation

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
    operation.get("/boxes")
    |> operation.set_header("Authorization", "Bearer " <> token)
    |> helpers.dispatch(context)
  assert 200 == response.status
  let assert Ok(schema.Boxes([listed])) =
    json.parse_bits(response.body, schema.boxes_decoder())
  assert box == listed
  // TODO update and list revisions
}
