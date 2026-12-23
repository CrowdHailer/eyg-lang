@external(javascript, "node:path", "relative")
pub fn relative(from: String, to: String) -> String

@external(javascript, "node:path", "isAbsolute")
pub fn is_absolute(path: String) -> Bool

@external(javascript, "node:path", "join")
pub fn join(base: String, name: String) -> String

/// Joining two components uses the native separator.
pub fn separator() -> String {
  case join("a", "b") {
    "a/b" -> "/"
    _ -> "\\"
  }
}
