//// A workspace maps virtual paths to a checked host directory.
//// Only the host configuring a workspace should use `path` and `read_env_file`.

import gleam/option.{type Option}
import gleam/result
import simplifile.{type FileError}

pub type Root

@external(javascript, "./internal/workspace_fs_ffi.mjs", "discover")
pub fn discover() -> Result(Option(Root), String)

@external(javascript, "./internal/workspace_fs_ffi.mjs", "cwd")
pub fn cwd(root: Root) -> String

@external(javascript, "./internal/workspace_fs_ffi.mjs", "open")
pub fn open(directory: String) -> Result(Root, String)

@external(javascript, "./internal/workspace_fs_ffi.mjs", "path")
pub fn path(root: Root) -> String

@external(javascript, "./internal/workspace_fs_ffi.mjs", "access")
fn access(
  root: Root,
  path: String,
  mode: String,
  run: fn(String) -> Result(a, FileError),
) -> Result(a, FileError)

pub fn read_file(root, path) {
  access(root, path, "read", simplifile.read)
  |> result.map_error(simplifile.describe_error)
}

/// Privileged startup read of an explicitly selected .eyg/env file.
pub fn read_env_file(root, path) {
  access(root, path, "env", simplifile.read)
  |> result.map_error(simplifile.describe_error)
}

pub fn read_file_range(root, path, offset, limit) {
  case offset < 0 || limit < 0 {
    True -> Error(simplifile.Einval)
    False -> access(root, path, "read", read_at_offset(_, offset, limit))
  }
}

@external(javascript, "./internal/file_ffi.mjs", "readAtOffset")
fn read_at_offset(
  path: String,
  offset: Int,
  limit: Int,
) -> Result(BitArray, FileError)

pub fn file_info(root, path) {
  use info <- result.map(access(root, path, "read", simplifile.file_info))
  #(simplifile.file_info_type(info), info.size)
}

@external(javascript, "./internal/workspace_fs_ffi.mjs", "readDirectory")
pub fn read_directory(
  root: Root,
  path: String,
) -> Result(List(String), FileError)

pub fn write_file(root, path, contents) {
  access(root, path, "write", simplifile.write(_, contents))
  |> result.map_error(simplifile.describe_error)
}

pub fn write_file_bits(root, path, contents) {
  access(root, path, "write", simplifile.write_bits(_, contents))
}

pub fn append_file_bits(root, path, contents) {
  access(root, path, "write", simplifile.append_bits(_, contents))
}

pub fn set_permissions(root, path, permissions) {
  access(root, path, "mutate", simplifile.set_permissions_octal(_, permissions))
  |> result.map_error(simplifile.describe_error)
}

pub fn create_directory(root, path) {
  access(root, path, "mkdir", simplifile.create_directory_all)
  |> result.map_error(simplifile.describe_error)
}

/// Delete a file or an empty directory. Never recursively remove secret trees.
@external(javascript, "./internal/workspace_fs_ffi.mjs", "remove")
pub fn delete_file(root: Root, path: String) -> Result(Nil, FileError)

/// Trusted startup only. Read a host file outside the workspace without
/// following project links or interpreting it as a virtual path.
@external(javascript, "./internal/workspace_fs_ffi.mjs", "readExternal")
pub fn read_external(root: Root, file: String) -> Result(String, FileError)
