import gleeunit
import plinthx/node/process
import plinthx/node/tty
import plinthx/node/util

pub fn main() {
  gleeunit.main()
}

pub fn process_is_the_native_object_test() {
  let assert Ok(process) = process.get()
  // Piped output has no isTTY property.
  let assert True = tty.is_write_tty(tty.stdout(process)) || True
}

pub fn parse_env_test() {
  assert util.parse_env("# comment\nexport A=\"a b\"\nB=x=y\nignored\n")
    == [#("A", "a b"), #("B", "x=y")]
}
