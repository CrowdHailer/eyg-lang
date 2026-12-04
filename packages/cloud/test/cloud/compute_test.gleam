import cloud/compute
import cloud/file_system
import cloud/helpers
import cloud/storage
import gleam/int
import gleam/option.{None, Some}
import multiformats/cid/v1
import unixfs/mfs

pub fn create_box_test() {
  let context = helpers.context()
  let name1 = int.to_base16(int.random(100_000_000))
  let name2 = int.to_base16(int.random(100_000_000))
  let assert Ok(row) = compute.create_named_box(context, name1, None)
  let assert Ok(_row) = compute.create_named_box(context, name2, Some(row.seq))
  let assert Ok([b2, b1]) = compute.list_boxes(context)
  assert Some(name2) == b2.name
  assert Some(name1) == b1.name
}

pub fn read_box_filesystem_test() {
  let context = helpers.context()
  let assert Ok(empty) = compute.files(context, file_system.empty())
  let assert Ok(Ok(root)) =
    compute.files(context, file_system.write(empty, "/hello.txt", <<"world">>))

  let assert Ok(row) = compute.create_unnamed_box(context, root)

  let assert Ok(Some(box)) = storage.get_box(context, row.entity_id)
  let assert Some(key) = box.root
  let assert Ok(#(stored, _)) = v1.from_string(key)
  assert stored == root
  assert compute.files(context, file_system.read(stored, "/hello.txt"))
    == Ok(Ok(<<"world">>))

  let other = helpers.context()
  assert storage.get_box(other, row.entity_id) == Ok(None)
  assert compute.create_unnamed_box(other, root)
    == Error(compute.FilesystemError("not found"))
  // Even copying the root block must not grant access to the owner's file.
  let assert Ok(directory) = compute.files(context, mfs.Get(root, mfs.Done))
  let assert Ok(_) = compute.files(other, mfs.Put(directory, mfs.Done))
  assert compute.create_unnamed_box(other, root)
    == Error(compute.FilesystemError("not found"))
  assert compute.list_boxes(other) == Ok([])
}
// TODO test that creating a box with an unknown cid is not possible
// TODO test that it needs a dir root
// TODO error for inserting the same name
