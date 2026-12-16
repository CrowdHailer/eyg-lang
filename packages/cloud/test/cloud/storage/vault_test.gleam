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

pub fn opens_values_sealed_by_the_original_vault_test() {
  let key = vault.key("compatibility-test-key")
  // This v1 value was sealed using the original Erlang adapter.
  let sealed =
    "Ad9iZQV/y6W72nNH2dvWgjU12+4XhlR66kZs+pfd0zWvp3Pgv04RQNOLOtdngkUy"
  assert Ok("synthetic v1 secret")
    == vault.open(key, sealed, for: "test-org/secrets/TOKEN")
}
