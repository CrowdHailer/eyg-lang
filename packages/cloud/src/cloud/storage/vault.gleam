//// Values are sealed before they are stored, so the database never holds them in plain text.
//// Sealing is AES-256-GCM with a key derived from the service's `SECRET_KEY_BASE`.
//// A value is sealed for a purpose, such as the organisation and name of a secret,
//// and only opens for the same purpose, so a sealed value copied elsewhere does not open.

import gleam/bit_array
import gleam/crypto
import gleam/result
import kryptos/aead
import kryptos/block

pub opaque type Key {
  Key(context: aead.AeadContext)
}

/// The key for sealing values, a different `secret_key_base` cannot open them.
pub fn key(secret_key_base: String) -> Key {
  let bits =
    crypto.hmac(<<secret_key_base:utf8>>, crypto.Sha256, <<
      "cloud/storage/vault":utf8,
    >>)
  // HMAC-SHA256 always produces the 32 bytes required for AES-256.
  let assert Ok(cipher) = block.aes_256(bits)
  Key(aead.gcm(cipher))
}

// The version of the sealed form, the nonce and the tag are before the cipher text.
const version = 1

/// The value sealed for the purpose, as text to store.
/// Sealing the same value again gives different text.
pub fn seal(key: Key, value: String, for purpose: String) -> String {
  let nonce = crypto.strong_random_bytes(12)
  let assert Ok(#(cipher, tag)) =
    aead.seal_with_aad(
      key.context,
      nonce:,
      plaintext: <<value:utf8>>,
      additional_data: <<purpose:utf8>>,
    )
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
      use plain <- result.try(
        aead.open_with_aad(
          key.context,
          nonce:,
          tag:,
          ciphertext: cipher,
          additional_data: <<purpose:utf8>>,
        ),
      )
      bit_array.to_string(plain)
    }
    _ -> Error(Nil)
  }
}
