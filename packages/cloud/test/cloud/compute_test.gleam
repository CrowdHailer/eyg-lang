import cloud/compute
import cloud/helpers
import cloud/storage/data
import gleam/int
import gleam/option.{None, Some}
import multiformats/cid/v1
import unixfs/mfs
import unixfs/mfs/in_memory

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
  let effect = mfs.write(Some(mfs.Directory([])), ["hello.txt"], <<"world">>)
  let assert #(Ok(Ok(entry)), _) = in_memory.run(effect, [])
  let stored = mfs.identify(entry)

  let context = helpers.context()

  let assert Ok(row) = compute.create_unnamed_box(context, stored.cid)

  let assert Ok(Some(box)) =
    data.get_box(context.conn, context.organisation, row.entity_id)
  assert Some(v1.to_string(stored.cid)) == box.root
}
// TODO test that creating a box with an unknown cid is not possible
// TODO error for inserting the same name
