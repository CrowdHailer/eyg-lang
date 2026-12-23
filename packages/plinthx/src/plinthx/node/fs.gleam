//// Synchronous filesystem metadata and file operations for local settings.

pub type Stats

@external(javascript, "./fs_ffi.mjs", "lstat")
pub fn lstat(path: String) -> Result(Stats, String)

@external(javascript, "./fs_ffi.mjs", "isDirectory")
pub fn is_directory(stats: Stats) -> Bool

@external(javascript, "./fs_ffi.mjs", "isFile")
pub fn is_file(stats: Stats) -> Bool

@external(javascript, "./fs_ffi.mjs", "nlink")
pub fn nlink(stats: Stats) -> Int

@external(javascript, "./fs_ffi.mjs", "mode")
pub fn mode(stats: Stats) -> Int

@external(javascript, "./fs_ffi.mjs", "mkdir")
pub fn mkdir_recursive(path: String, mode: Int) -> Result(Nil, String)

@external(javascript, "./fs_ffi.mjs", "writeExclusive")
pub fn write_exclusive(
  path: String,
  data: String,
  mode: Int,
) -> Result(Nil, String)

@external(javascript, "./fs_ffi.mjs", "rename")
pub fn rename(from: String, to: String) -> Result(Nil, String)

@external(javascript, "./fs_ffi.mjs", "read")
pub fn read_utf8(path: String) -> Result(String, String)
