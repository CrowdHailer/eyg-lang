import cloud/access
import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/apex/context
import cloud/file_system
import cloud/helpers
import cloud/identity
import cloud/storage
import cloud/storage/vault
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import multiformats/cid/v1
import ogre/operation
import unixfs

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

  let bytes = <<"hello", 0, 255>>
  let path = ["notes", "today.txt"]
  let response =
    client.write_file_operation(token, box.id, None, path, bytes)
    |> helpers.dispatch(context)

  assert 201 == response.status
  let assert Ok(written) =
    json.parse_bits(response.body, schema.revision_decoder())

  let response =
    client.box_revisions_operation(token, box.id)
    |> helpers.dispatch(context)

  let assert Ok(revisions) = client.box_revisions_response(response)
  assert [written] == revisions.revisions

  let assert Ok(#(root, <<>>)) = v1.from_string(written.root)
  let box_context =
    storage.new(
      context.conn,
      org,
      context.bucket,
      vault.key(context.secret_key_base),
    )
  assert Ok(Ok(bytes))
    == storage.run(box_context, file_system.read(root, "/notes/today.txt"))

  let bytes = <<"future">>
  let path = ["notes", "tomorrow.txt"]
  let response =
    client.write_file_operation(token, box.id, Some(written.seq), path, bytes)
    |> helpers.dispatch(context)
  assert 201 == response.status
  let assert Ok(written2) =
    json.parse_bits(response.body, schema.revision_decoder())

  let response =
    client.box_revisions_operation(token, box.id)
    |> helpers.dispatch(context)

  let assert Ok(revisions) = client.box_revisions_response(response)
  assert [written2, written] == revisions.revisions

  // TODO move this to client.list_entries
  let response =
    operation.get("/roots/" <> written2.root <> "/entries/notes")
    |> operation.set_header("Authorization", "Bearer " <> token)
    |> helpers.dispatch(context)

  assert 200 == response.status
  let assert Ok(entries) = unixfs.decode_directory(response.body)
  assert ["today.txt", "tomorrow.txt"]
    == list.map(entries, fn(link) { link.name })
}

pub fn stale_delete_preserves_an_unrelated_write_test() {
  let context = helpers.apex_context()
  let #(token, id) = new_box(context)
  let path = ["notes", "today.txt"]
  let assert Ok(written) =
    write(context, token, id, None, path, <<"hello", 0, 255>>)
    |> client.write_file_response

  let assert Ok(updated) =
    write(context, token, id, Some(written.seq), path, <<"updated">>)
    |> client.write_file_response
  let response =
    client.delete_entry_operation(token, id, Some(written.seq), path)
    |> helpers.dispatch(context)
  assert 409 == response.status

  let sibling = ["notes", "tomorrow.txt"]
  let assert Ok(_) =
    write(context, token, id, Some(updated.seq), sibling, <<"future">>)
    |> client.write_file_response

  let assert Ok(revision) =
    client.delete_entry_operation(token, id, Some(updated.seq), path)
    |> helpers.dispatch(context)
    |> client.delete_entry_response
  assert ["tomorrow.txt"] == entries(context, token, revision.root, "notes")
}

pub fn disjoint_stale_writes_merge_and_repeating_a_write_is_a_no_op_test() {
  let context = helpers.apex_context()
  let #(token, id) = new_box(context)
  let a = ["notes", "a.txt"]
  let b = ["notes", "b.txt"]
  let assert Ok(first) =
    write(context, token, id, None, a, <<"a">>) |> client.write_file_response
  let assert Ok(merged) =
    write(context, token, id, None, b, <<"b">>) |> client.write_file_response
  assert ["a.txt", "b.txt"] == entries(context, token, merged.root, "notes")
  assert Ok(merged)
    == {
      write(context, token, id, None, a, <<"a">>) |> client.write_file_response
    }
  assert revisions(context, token, id) == [merged, first]
}

fn new_box(context: context.Context) {
  let identity.Session(owner, token) = helpers.user(context.conn)
  let org = helpers.organisation("test")
  assert Ok(Nil) == access.create_organisation(context.conn, org, owner)
  let assert Ok(box) =
    client.create_box_operation(token, "default")
    |> helpers.dispatch(context)
    |> client.create_box_response
  #(token, box.id)
}

fn write(context, token, id, previous, path, bytes) {
  client.write_file_operation(token, id, previous, path, bytes)
  |> helpers.dispatch(context)
}

fn revisions(context, token, id) {
  let assert Ok(history) =
    client.box_revisions_operation(token, id)
    |> helpers.dispatch(context)
    |> client.box_revisions_response
  history.revisions
}

fn entries(context, token, root, path) {
  let response =
    operation.get("/roots/" <> root <> "/entries/" <> path)
    |> operation.set_header("Authorization", "Bearer " <> token)
    |> helpers.dispatch(context)
  assert 200 == response.status
  let assert Ok(entries) = unixfs.decode_directory(response.body)
  list.map(entries, fn(link) { link.name })
}
