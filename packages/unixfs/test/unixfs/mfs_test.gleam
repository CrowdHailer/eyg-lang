import gleam/list
import gleam/string
import simplifile
import unixfs/changes
import unixfs/mfs
import unixfs/mfs/in_memory.{run}

pub fn segment_names_test() {
  let assert Ok(name) = mfs.segment(".résumé %\\.txt")
  assert ".résumé %\\.txt" == mfs.segment_to_string(name)
  list.each(["", ".", "..", "a/b", "a\u{0}b"], fn(name) {
    assert Error(mfs.InvalidSegment(name)) == mfs.segment(name)
  })
}

pub fn plain_paths_test() {
  let assert Ok(path) = mfs.path("notes/today.txt")
  assert Ok(path) == mfs.path("/notes/today.txt")
  assert "/notes/today.txt" == mfs.path_to_string(path)
  assert Ok([]) == mfs.path("/")
  assert Error(mfs.EmptyPath) == mfs.path("")
  list.each(
    ["notes//today.txt", "notes/", "./notes", "notes/../today.txt"],
    fn(text) {
      let assert Error(mfs.InvalidSegment(_)) = mfs.path(text)
    },
  )
}

pub fn resolves_relative_and_absolute_paths_test() {
  let assert Ok(file) = mfs.path("/src/pages/main.eyg")
  let directory = mfs.parent(file)
  assert mfs.path("/src/helpers/util.eyg")
    == mfs.resolve_path(directory, "../helpers//./util.eyg")
  assert mfs.path("/helpers/util.eyg")
    == mfs.resolve_path(directory, "/helpers/util.eyg")
  assert Ok([]) == mfs.resolve_path(directory, "../../")
  assert Error(mfs.AboveRoot) == mfs.resolve_path(directory, "../../../outside")
  assert Error(mfs.AboveRoot) == mfs.resolve_path(directory, "/../outside")
  assert Error(mfs.EmptyPath) == mfs.resolve_path(directory, "")
  assert Error(mfs.InvalidSegment("bad\u{0}"))
    == mfs.resolve_path(directory, "bad\u{0}/../file")
}

pub fn then_with_plain_values_test() {
  let effect = {
    use value <- mfs.then(mfs.Done(41))
    mfs.Done(value + 1)
  }
  assert #(Ok(42), []) == run(effect, [])
}

pub fn then_can_recover_from_missing_path_test() {
  let root = mfs.Directory([])
  let fallback = mfs.File(<<"fallback">>)
  let assert Ok(path) = mfs.path("file.txt")
  let effect = {
    use outcome <- mfs.then(mfs.read(root, path))
    assert Error(simplifile.Enoent) == outcome
    use stored <- mfs.then(mfs.Put(fallback, mfs.Done))
    use entry <- mfs.then(mfs.Get(stored.cid, mfs.Done))
    mfs.Done(entry == fallback)
  }
  let assert #(Ok(True), [_, _]) =
    run(effect, [#(mfs.identify(root).cid, root)])
}

/// Write all files into the tree. Could become public API.
fn tree(files: List(#(String, String)), blocks) {
  let effect =
    list.fold(files, mfs.Done(Ok(mfs.Directory([]))), fn(effect, file) {
      let #(path, contents) = file
      let assert Ok(path) = mfs.path(path)
      use entry <- mfs.then(effect)
      use entry <- mfs.try(entry)
      use entry <- mfs.then(mfs.make_directory_all(entry, mfs.parent(path)))
      use entry <- mfs.try(entry)
      mfs.write(entry, path, <<contents:utf8>>)
    })
  let effect = {
    use entry <- mfs.then(effect)
    use entry <- mfs.try(entry)
    use stored <- mfs.Put(entry)
    mfs.Done(Ok(stored))
  }
  let assert #(Ok(Ok(stored)), blocks) = run(effect, blocks)
  #(stored.cid, blocks)
}

pub fn diff_test() {
  let #(old, blocks) =
    tree(
      [
        #("a.txt", "a"),
        #("lib/b.txt", "b"),
        #("lib/c.txt", "c"),
        #("same/d.txt", "d"),
      ],
      [],
    )
  let #(new, blocks) =
    tree(
      [
        #("a.txt", "changed"),
        #("lib/b.txt", "b"),
        #("new.txt", "n"),
        #("same/d.txt", "d"),
      ],
      blocks,
    )
  let assert #(Ok(paths), _) = run(mfs.diff(old, new), blocks)
  assert ["/a.txt", "/lib/c.txt", "/new.txt"] == sorted_paths(paths)
  let assert #(Ok([]), _) = run(mfs.diff(old, old), blocks)
}

pub fn diff_file_and_directory_test() {
  let #(old, blocks) = tree([#("x", "file")], [])
  let #(new, blocks) = tree([#("x/y.txt", "y")], blocks)
  let assert #(Ok(paths), _) = run(mfs.diff(old, new), blocks)
  assert ["/x", "/x/y.txt"] == sorted_paths(paths)
}

fn sorted_paths(paths) {
  paths |> list.map(mfs.path_to_string) |> list.sort(string.compare)
}

pub fn replace_directory_test() {
  let #(old, blocks) =
    tree([#("top.txt", "t"), #("project/src/a.txt", "a")], [])
  let #(replacement, blocks) = tree([#("build/b.txt", "b")], blocks)
  let path = fn(text) {
    let assert Ok(path) = mfs.path(text)
    path
  }
  let effect = {
    use replacement <- mfs.Get(replacement)
    use links <- mfs.then(mfs.read_directory(replacement, []))
    let assert Ok(links) = links
    use root <- mfs.Get(old)
    use root <- mfs.then(mfs.replace_directory(root, path("project"), links))
    use root <- mfs.try(root)
    use top <- mfs.then(mfs.read(root, path("top.txt")))
    use moved <- mfs.then(mfs.read(root, path("project/build/b.txt")))
    use gone <- mfs.then(mfs.read(root, path("project/src/a.txt")))
    mfs.Done(Ok(#(top, moved, gone)))
  }
  let assert #(Ok(Ok(#(top, moved, gone))), _) = run(effect, blocks)
  assert top == Ok(<<"t">>)
  assert moved == Ok(<<"b">>)
  assert gone == Error(simplifile.Enoent)
}

pub fn replace_directory_requires_existing_directory_test() {
  let #(old, blocks) = tree([#("file.txt", "f")], [])
  let effect = fn(text) {
    let assert Ok(path) = mfs.path(text)
    use root <- mfs.Get(old)
    mfs.replace_directory(root, path, [])
  }
  let assert #(Ok(Error(simplifile.Enotdir)), _) =
    run(effect("file.txt"), blocks)
  let assert #(Ok(Error(simplifile.Enoent)), _) = run(effect("missing"), blocks)
  let assert #(Ok(Ok(mfs.Directory([]))), _) = run(effect("/"), blocks)
}

pub fn changes_test() {
  let #(old, blocks) =
    tree(
      [
        #("same", "a"),
        #("edit", "a"),
        #("gone/x", "x"),
        #("file_to_dir", ""),
        #("dir_to_file/y", "y"),
      ],
      [],
    )
  let #(new, blocks) =
    tree(
      [
        #("same", "a"),
        #("edit", "b"),
        #("file_to_dir/y", ""),
        #("dir_to_file", "z"),
      ],
      blocks,
    )
  let assert #(Ok(edits), _) = run(changes.between("/p", old, new), blocks)
  assert edits
    == [
      changes.DeleteFile("/p/dir_to_file/y"),
      changes.DeleteFile("/p/dir_to_file"),
      changes.WriteFile("/p/dir_to_file", <<"z">>),
      changes.WriteFile("/p/edit", <<"b">>),
      changes.DeleteFile("/p/file_to_dir"),
      changes.MakeDirectory("/p/file_to_dir"),
      changes.WriteFile("/p/file_to_dir/y", <<>>),
      changes.DeleteFile("/p/gone/x"),
      changes.DeleteFile("/p/gone"),
    ]
  assert run(changes.between("/", old, old), []) == #(Ok([]), [])
}
