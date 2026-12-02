import cloud/compute/box
import cloud/file_system
import cloud/helpers
import pog

// Recording fails.
fn failing(_storage) {
  Error(pog.QueryTimeout)
}

pub fn a_change_is_recorded_with_what_became_of_it_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let id = helpers.box(context, "home").pointer.id
  let assert Ok(home) = box.latest(context, id)
  let write = fn(base, path, code) {
    let assert Ok(Ok(root)) =
      box.files(context, file_system.write(base, path, <<code:utf8>>))
    root
  }
  // If what became of the change cannot be recorded the box does not change.
  let root = write(home.root, "/a.txt", "a")
  let assert Error(box.Failed(_)) =
    box.merge_with(running, id, home.root, root, fn(_, storage) {
      failing(storage)
    })
  assert Ok(home) == box.latest(context, id)
  // The record is given the box after the change, or the box that refused it.
  let assert Ok(box.Accepted(changed)) =
    box.merge_with(running, id, home.root, root, fn(merged, _) {
      let assert box.Accepted(after) = merged
      assert after.sequence > home.sequence
      Ok(Nil)
    })
  let invalid = write(changed.root, "/bad.eyg", "!int_add(1, \"two\")")
  let assert Ok(box.Refused(box.Invalid(_), _)) =
    box.merge_with(running, id, changed.root, invalid, fn(merged, _) {
      let assert box.Refused(box.Invalid(_), refused) = merged
      assert refused == changed
      Ok(Nil)
    })
  // A refused change is recorded too, failing to record it is a failure.
  let assert Error(box.Failed(_)) =
    box.merge_with(running, id, changed.root, invalid, fn(_, storage) {
      failing(storage)
    })
}
