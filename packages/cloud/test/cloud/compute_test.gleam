//// The boxes of an organisation, their files and the organisation's secrets, through the Compute interface.

import cloud/compute.{Directory, File, Pointer}
import cloud/compute/box
import cloud/file_system
import cloud/helpers
import cloud/storage
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import multiformats/cid/v1
import unixfs/mfs

pub fn create_box_test() {
  let context = helpers.context()
  // A box name is lowercase.
  let name1 = string.lowercase(int.to_base16(int.random(100_000_000)))
  let name2 = string.lowercase(int.to_base16(int.random(100_000_000)))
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

fn names(node) {
  let assert Directory(entries) = node
  list.map(entries, fn(entry) { entry.0 })
}

fn read(context, box: compute.Box, path) {
  let assert Ok(#(_, node)) = compute.read(context, box.pointer, path)
  node
}

fn write(running, box: compute.Box, path, contents) {
  compute.write_file(running, box.pointer, path, <<
    contents:utf8,
  >>)
}

pub fn creating_a_box_needs_a_stored_directory_test() {
  let context = helpers.context()
  // The empty directory has not been stored in this organisation.
  let directory = mfs.identify(mfs.Directory([])).cid
  assert compute.create_unnamed_box(context, directory)
    == Error(compute.FilesystemError("not found"))
  let file = mfs.identify(mfs.File(<<"hello">>)).cid
  assert compute.create_unnamed_box(context, file)
    == Error(compute.FilesystemError("Expected a directory root"))
}

pub fn a_named_box_starts_empty_test() {
  let context = helpers.context()
  let home = helpers.box(context, "home")
  assert Some("home") == home.name
  assert 0 == home.pointer.sequence
  assert Ok(home) == compute.get_box(context, home.pointer.id)
  assert [] == names(read(context, home, "/"))
  // Boxes are only found in their organisation.
  let other = helpers.context()
  assert Error(box.Missing) == compute.get_box(other, home.pointer.id)
}

pub fn box_names_are_unique_and_lowercase_test() {
  let context = helpers.context()
  let assert Ok(row) = compute.create_named_box(context, "home", None)
  let version = Some(row.seq)
  assert Error(box.Taken) == compute.create_named_box(context, "home", version)
  let assert Error(box.Invalid(_)) =
    compute.create_named_box(context, "My Box", version)
  // Another organisation can use the name.
  let assert Ok(_) = compute.create_named_box(helpers.context(), "home", None)
  let assert Ok([listed]) = compute.list_boxes(context)
  assert Some("home") == listed.name
}

pub fn a_box_is_named_after_the_names_it_was_read_with_test() {
  let context = helpers.context()
  let assert Ok(None) = compute.names_version(context)
  let assert Ok(_) = compute.create_named_box(context, "home", None)
  // The names changed since they were read.
  assert Error(box.Outdated) == compute.create_named_box(context, "work", None)
  let assert Ok(version) = compute.names_version(context)
  let assert Ok(_) = compute.create_named_box(context, "work", version)
  assert Error(box.Outdated)
    == compute.create_named_box(context, "play", version)
}

pub fn write_read_and_delete_files_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let home = helpers.box(context, "home")
  let assert Ok(written) = write(running, home, "/notes/todo.txt", "milk")
  assert written.pointer.sequence > home.pointer.sequence
  assert written.root != home.root
  assert File(<<"milk">>) == read(context, written, "/notes/todo.txt")
  assert ["todo.txt"] == names(read(context, written, "/notes"))
  // A root never changes, so its files are read without the box.
  assert Ok(<<"milk">>)
    == compute.file_at(context, written.root, "notes/todo.txt")
  // Earlier revisions are kept.
  assert !list.contains(names(read(context, home, "/")), "notes")
  let assert Error(box.Missing) = compute.read(context, home.pointer, "/notes")

  let assert Ok(deleted) =
    compute.delete_file(running, written.pointer, "/notes")
  assert deleted.pointer.sequence > written.pointer.sequence
  assert deleted.root == home.root
}

pub fn changes_from_the_same_revision_are_merged_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let home = helpers.box(context, "home")
  let assert Ok(_) = write(running, home, "/a.txt", "a")
  let assert Ok(merged) = write(running, home, "/b.txt", "b")
  let added =
    list.filter(names(read(context, merged, "/")), fn(name) {
      !list.contains(names(read(context, home, "/")), name)
    })
  assert ["a.txt", "b.txt"] == added
  // The same change again is not a conflict, a different one is.
  let assert Ok(_) = write(running, home, "/a.txt", "a")
  assert Error(box.Conflict(["/a.txt"]))
    == write(running, home, "/a.txt", "other")
}

pub fn every_module_type_checks_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let home = helpers.box(context, "home")
  let assert Ok(one) = write(running, home, "/one.eyg", "1")
  let assert Error(box.Invalid([error, ..])) =
    write(running, one, "/main.eyg", "import \"./two.eyg\"")
  assert string.starts_with(error, "/main.eyg: ")
  let assert Ok(main) =
    write(running, one, "/main.eyg", "!int_add(1, import \"./one.eyg\")")
  // Removing a module that is still imported is rejected.
  let assert Error(box.Invalid(_)) =
    compute.delete_file(running, main.pointer, "/one.eyg")
  // A change that is valid from its revision but not once merged is rejected.
  let assert Error(box.Invalid([error])) =
    write(running, one, "/one.eyg", "\"one\"")
  assert string.starts_with(error, "/main.eyg: ")
  // The box is where the last accepted change left it.
  assert Ok(main) == compute.get_box(context, home.pointer.id)
}

fn clone(context, from, name) {
  let assert Ok(version) = compute.names_version(context)
  use row <- result.try(compute.clone_box(context, from, name, version))
  compute.named_box(context, row)
}

pub fn clone_a_box_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let home = helpers.box(context, "home")
  let assert Ok(a) = write(running, home, "/a.txt", "a")
  let assert Ok(b) = write(running, a, "/a.txt", "b")
  let assert Ok(copy) = clone(context, b.pointer, "copy")
  assert copy.root == b.root
  // A clone can be made from any revision.
  let assert Ok(old) = clone(context, a.pointer, "old")
  assert old.root == a.root
  let assert Ok(empty) = clone(context, home.pointer, "empty")
  assert empty.root == home.root
  // The boxes change independently.
  let assert Ok(changed) = write(running, copy, "/a.txt", "c")
  assert File(<<"c">>) == read(context, changed, "/a.txt")
  assert Ok(b) == compute.get_box(context, home.pointer.id)
  let earlier = Pointer(home.pointer.id, home.pointer.sequence - 1)
  let assert Error(box.Missing) = clone(context, earlier, "earlier")
}

pub fn no_change_is_lost_to_another_at_the_same_time_test() {
  let context = helpers.context()
  let running = helpers.running(context)
  let home = helpers.box(context, "home")
  let replies = process.new_subject()
  let writes = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
  list.each(writes, fn(i) {
    process.spawn(fn() {
      let path = "/" <> int.to_string(i) <> ".txt"
      process.send(replies, write(running, home, path, "x"))
    })
  })
  list.each(writes, fn(_) {
    let assert Ok(Ok(_)) = process.receive(replies, 5000)
  })
  let assert Ok(latest) = compute.get_box(context, home.pointer.id)
  assert list.length(names(read(context, latest, "/")))
    == list.length(names(read(context, home, "/"))) + 10
}

pub fn secrets_are_per_organisation_test() {
  let context = helpers.context()
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "abc")
  let assert Ok(Nil) = compute.set_secret(context, "A_KEY", "def")
  let assert Error(box.Invalid(_)) = compute.set_secret(context, "lower", "x")
  assert Ok(["A_KEY", "TOKEN"]) == compute.secret_names(context)
  assert Ok([]) == compute.secret_names(helpers.context())
  let assert Ok(Nil) = compute.delete_secret(context, "TOKEN")
  assert Ok(["A_KEY"]) == compute.secret_names(context)
}
// Terminals
