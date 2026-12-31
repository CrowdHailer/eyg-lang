//// Describe work on a UnixFS tree in terms of the file effects a host can
//// approve or apply. Equal subtrees need no block reads.

import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import multiformats/cid/v1
import unixfs
import unixfs/mfs

pub type FileEffect {
  ReadFile(path: String, size: Int)
  ReadDirectory(path: String)
  WriteFile(path: String, contents: BitArray)
  DeleteFile(path: String)
  MakeDirectory(path: String)
}

/// The writes, deletes and directory creations that change one tree into
/// another. Deletions include each descendant, so a policy that protects a
/// child also protects it when a parent is replaced or removed.
pub fn between(
  path: String,
  old: v1.Cid,
  new: v1.Cid,
) -> mfs.Effect(List(FileEffect)) {
  change(path, Some(old), Some(new))
}

fn change(path: String, old: Option(v1.Cid), new: Option(v1.Cid)) {
  case old, new {
    _, _ if old == new -> mfs.Done([])
    Some(old), Some(new) if old.content_type != new.content_type -> {
      use remove <- mfs.then(change(path, Some(old), None))
      use add <- mfs.then(change(path, None, Some(new)))
      mfs.Done(list.append(remove, add))
    }
    Some(old), None if old.content_type == unixfs.raw_code ->
      mfs.Done([DeleteFile(path)])
    _, Some(new) if new.content_type == unixfs.raw_code -> {
      use entry <- mfs.Get(new)
      let assert mfs.File(bytes) = entry
      mfs.Done([WriteFile(path, bytes)])
    }
    _, _ -> {
      use before <- mfs.then(children(old))
      use after <- mfs.then(children(new))
      let names =
        dict.merge(before, after)
        |> dict.keys
        |> list.sort(string.compare)
      let prefix = case path {
        "/" -> "/"
        _ -> path <> "/"
      }
      use groups <- mfs.then(
        mfs.each(names, fn(name) {
          change(
            prefix <> name,
            dict.get(before, name) |> option.from_result,
            dict.get(after, name) |> option.from_result,
          )
        }),
      )
      let edits = list.flatten(groups)
      mfs.Done(case old, new {
        None, _ -> [MakeDirectory(path), ..edits]
        _, None -> list.append(edits, [DeleteFile(path)])
        _, _ -> edits
      })
    }
  }
}

fn children(directory) {
  case directory {
    None -> mfs.Done(dict.new())
    Some(cid) -> {
      use entry <- mfs.Get(cid)
      let assert mfs.Directory(links) = entry
      links
      |> list.map(fn(link) { #(unixfs.segment_to_string(link.name), link.cid) })
      |> dict.from_list
      |> mfs.Done
    }
  }
}
