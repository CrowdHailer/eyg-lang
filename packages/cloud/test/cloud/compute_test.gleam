import cloud/compute
import cloud/helpers
import gleam/int
import gleam/option.{None, Some}

pub fn create_box_test() {
  let context = helpers.context()
  let name1 = int.to_base16(int.random(100_000_000))
  let name2 = int.to_base16(int.random(100_000_000))
  let assert Ok(row) = compute.create_box(context, name1, None)
  let assert Ok(_row) = compute.create_box(context, name2, Some(row.seq))
  let assert Ok([b2, b1]) = compute.list_boxes(context)
  assert Some(name2) == b2.name
  assert Some(name1) == b1.name
}
// TODO error for inserting the same name
