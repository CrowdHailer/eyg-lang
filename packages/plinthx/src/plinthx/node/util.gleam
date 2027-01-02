//// Node utilities: https://nodejs.org/api/util.html

/// Parse the contents of a `.env` file, a line that is not a variable is ignored.
@external(javascript, "./util_ffi.mjs", "parseEnv")
pub fn parse_env(contents: String) -> List(#(String, String))
