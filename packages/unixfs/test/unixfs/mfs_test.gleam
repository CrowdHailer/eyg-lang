import gleam/list
import gleam/string
import simplifile
import unixfs/mfs
import unixfs/mfs/in_memory.{run}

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
  let effect = {
    use outcome <- mfs.then(mfs.read(root, ["file.txt"]))
    assert Error(simplifile.Enoent) == outcome
    use stored <- mfs.then(mfs.Put(fallback, mfs.Done))
    use entry <- mfs.then(mfs.Get(stored.cid, mfs.Done))
    mfs.Done(entry == fallback)
  }
  let assert #(Ok(True), [_, _]) =
    run(effect, [#(mfs.identify(root).cid, root)])
}

/// Write all files into the tree. Could become public API.
fn tree(files: List(#(List(String), String)), blocks) {
  let effect =
    list.fold(files, mfs.Done(Ok(mfs.Directory([]))), fn(effect, file) {
      let #(path, contents) = file
      use entry <- mfs.then(effect)
      use entry <- mfs.try(entry)
      use entry <- mfs.then(mfs.make_directory_all(
        entry,
        list.take(path, list.length(path) - 1),
      ))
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
        #(["a.txt"], "a"),
        #(["lib", "b.txt"], "b"),
        #(["lib", "c.txt"], "c"),
        #(["same", "d.txt"], "d"),
      ],
      [],
    )
  let #(new, blocks) =
    tree(
      [
        #(["a.txt"], "changed"),
        #(["lib", "b.txt"], "b"),
        #(["new.txt"], "n"),
        #(["same", "d.txt"], "d"),
      ],
      blocks,
    )
  let assert #(Ok(paths), _) = run(mfs.diff(old, new), blocks)
  assert [["a.txt"], ["lib", "c.txt"], ["new.txt"]]
    == list.sort(paths, fn(a, b) {
      string.compare(string.join(a, "/"), string.join(b, "/"))
    })
  let assert #(Ok([]), _) = run(mfs.diff(old, old), blocks)
}

pub fn diff_file_and_directory_test() {
  let #(old, blocks) = tree([#(["x"], "file")], [])
  let #(new, blocks) = tree([#(["x", "y.txt"], "y")], blocks)
  let assert #(Ok(paths), _) = run(mfs.diff(old, new), blocks)
  assert [["x"], ["x", "y.txt"]]
    == list.sort(paths, fn(a, b) {
      string.compare(string.join(a, "/"), string.join(b, "/"))
    })
}
