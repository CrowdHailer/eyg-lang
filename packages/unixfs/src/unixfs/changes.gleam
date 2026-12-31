//// File effects requested by a command on a UnixFS mount.

pub type FileEffect {
  ReadFile(path: String, size: Int)
  ReadDirectory(path: String)
  WriteFile(path: String, contents: BitArray)
  DeleteFile(path: String)
  MakeDirectory(path: String)
}
