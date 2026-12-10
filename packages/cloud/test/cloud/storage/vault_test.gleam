import cloud/storage/vault
import gleam/string

pub fn sealed_values_open_test() {
  let key = vault.key("base")
  let sealed = vault.seal(key, "s3cr3t-value", for: "org/TOKEN")
  assert !string.contains(sealed, "s3cr3t")
  assert Ok("s3cr3t-value") == vault.open(key, sealed, for: "org/TOKEN")
  // The same value is sealed differently each time.
  assert sealed != vault.seal(key, "s3cr3t-value", for: "org/TOKEN")
}

pub fn only_the_same_key_and_purpose_open_test() {
  let key = vault.key("base")
  let sealed = vault.seal(key, "value", for: "org/TOKEN")
  assert Error(Nil) == vault.open(vault.key("other"), sealed, for: "org/TOKEN")
  assert Error(Nil) == vault.open(key, sealed, for: "org/OTHER")
  assert Error(Nil) == vault.open(key, "not sealed", for: "org/TOKEN")
}
