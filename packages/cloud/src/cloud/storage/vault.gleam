//// Values are sealed before they are stored, so the database never holds them in plain text.
//// Sealing is AES-256-GCM with a key derived from the service's `SECRET_KEY_BASE`.
//// A value is sealed for a purpose, such as the organisation and name of a secret,
//// and only opens for the same purpose, so a sealed value copied elsewhere does not open.

import gleam/bit_array
import gleam/crypto
import gleam/result

pub opaque type Key {
  Key(bits: BitArray)
}

/// The key for sealing values, a different `secret_key_base` cannot open them.
pub fn key(secret_key_base: String) -> Key {
  Key(
    crypto.hmac(<<secret_key_base:utf8>>, crypto.Sha256, <<
      "cloud/storage/vault":utf8,
    >>),
  )
}

// The version of the sealed form, the nonce and the tag are before the cipher text.
const version = 1

/// The value sealed for the purpose, as text to store.
/// Sealing the same value again gives different text.
pub fn seal(key: Key, value: String, for purpose: String) -> String {
  let nonce = crypto.strong_random_bytes(12)
  let #(cipher, tag) =
    encrypt(key.bits, nonce, <<value:utf8>>, <<purpose:utf8>>)
  bit_array.base64_encode(<<version, nonce:bits, tag:bits, cipher:bits>>, False)
}

/// The value, if it was sealed with the key for the same purpose.
pub fn open(
  key: Key,
  sealed: String,
  for purpose: String,
) -> Result(String, Nil) {
  use bits <- result.try(bit_array.base64_decode(sealed))
  case bits {
    <<1, nonce:bytes-size(12), tag:bytes-size(16), cipher:bytes>> -> {
      use plain <- result.try(decrypt(
        key.bits,
        nonce,
        cipher,
        <<purpose:utf8>>,
        tag,
      ))
      bit_array.to_string(plain)
    }
    _ -> Error(Nil)
  }
}

@external(erlang, "cloud_vault_ffi", "encrypt")
fn encrypt(
  key: BitArray,
  nonce: BitArray,
  plain: BitArray,
  purpose: BitArray,
) -> #(BitArray, BitArray)

@external(erlang, "cloud_vault_ffi", "decrypt")
fn decrypt(
  key: BitArray,
  nonce: BitArray,
  cipher: BitArray,
  purpose: BitArray,
  tag: BitArray,
) -> Result(BitArray, Nil)
