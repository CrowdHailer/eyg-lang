//// File system operations for the paths written in programs.
//// Each takes the root of a file system and returns the effects needed on its blocks.

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import multiformats/cid/v1
import simplifile.{type FileError}
import touch_grass/file_system/read_directory
import touch_grass/source
import unixfs
import unixfs/mfs

pub fn empty_dir() {
  let stored = mfs.identify(mfs.Directory([]))
  stored.cid
}

pub fn parse_root(cid: String) -> Result(v1.Cid, Nil) {
  case v1.from_string(cid) {
    Ok(#(root, <<>>)) if root.content_type == unixfs.dag_pb_code -> Ok(root)
    _ -> Error(Nil)
  }
}

/// Resolve a box path from the source location. Published code has no base
/// directory, so only absolute paths are available to it.
pub fn resolve_from(
  origin: source.Origin,
  path: String,
) -> Result(List(mfs.Segment), FileError) {
  case origin, path {
    _, "/" <> _ | source.Inline, _ -> resolve_path([], path)
    source.Host(file), _ -> {
      use file <- result.try(
        mfs.path(file) |> result.replace_error(simplifile.Einval),
      )
      resolve_path(mfs.parent(file), path)
    }
    source.Content(_), _ | source.Release(..), _ -> Error(simplifile.Einval)
  }
}

fn resolve_path(base, path) {
  mfs.resolve_path(base, path) |> result.replace_error(simplifile.Einval)
}

/// The root of a file system with no files.
pub fn empty() -> mfs.Effect(v1.Cid) {
  use stored <- mfs.Put(mfs.Directory([]))
  mfs.Done(stored.cid)
}

fn at(
  path: String,
  then: fn(List(mfs.Segment)) -> mfs.Effect(Result(a, FileError)),
) -> mfs.Effect(Result(a, FileError)) {
  // Policy can rewrite the string passed to an effect. Validate that value too.
  mfs.try(resolve_path([], path), then)
}

pub fn write(root: mfs.Entry, path: String, contents: BitArray) {
  use parts <- at(path)
  mfs.write(root, parts, contents)
}

pub fn append(root: mfs.Entry, path: String, contents: BitArray) {
  use parts <- at(path)
  mfs.append(root, parts, contents)
}

pub fn make_directory(root: mfs.Entry, path: String) {
  use parts <- at(path)
  mfs.make_directory_all(root, parts)
}

pub fn delete(root: mfs.Entry, path: String) {
  use parts <- at(path)
  mfs.delete(root, parts)
}

pub fn read_range(
  root: mfs.Entry,
  path: String,
  offset: Int,
  limit: Int,
) -> mfs.Effect(Result(BitArray, FileError)) {
  use bytes <- mfs.then(read(root, path))
  use bytes <- mfs.try(bytes)
  let size = bit_array.byte_size(bytes)
  mfs.Done(case offset < 0 || limit < 0 {
    True -> Error(simplifile.Einval)
    False if offset >= size -> Ok(<<>>)
    False ->
      bit_array.slice(bytes, offset, int.min(limit, size - offset))
      |> result.replace_error(simplifile.Einval)
  })
}

/// The complete contents of a file.
pub fn read(
  root: mfs.Entry,
  path: String,
) -> mfs.Effect(Result(BitArray, FileError)) {
  use parts <- at(path)
  mfs.read(root, parts)
}

/// Read the contents of a directory in a file system at the given path.
///
/// Directory contents are not loaded from blob store.
pub fn read_directory(
  root: mfs.Entry,
  path: String,
) -> mfs.Effect(Result(List(#(String, read_directory.Entry)), FileError)) {
  use parts <- at(path)
  use links <- mfs.then(mfs.read_directory(root, parts))
  use links <- mfs.try(links)
  links
  |> list.map(fn(link) {
    let metadata = case link.cid.content_type == unixfs.raw_code {
      True -> read_directory.File(link.size)
      False -> read_directory.Directory
    }
    #(mfs.segment_to_string(link.name), metadata)
  })
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  |> Ok
  |> mfs.Done
}
