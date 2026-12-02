import gleam/bit_array
import gleam/string
import gleeunit/should
import showcase/reference

pub fn sha256_test() {
  reference.sha256(bit_array.from_string("abc"))
  |> bit_array.base16_encode
  |> string.lowercase
  |> should.equal(
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  reference.sha256(<<>>)
  |> bit_array.base16_encode
  |> string.lowercase
  |> should.equal(
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}

pub fn long_message_test() {
  // Two blocks of padding.
  reference.sha256(bit_array.from_string(string.repeat("a", 1000)))
  |> bit_array.base16_encode
  |> string.lowercase
  |> should.equal(
    "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3",
  )
}

pub fn reference_is_stable_test() {
  let assert Ok(a) = reference.of("{a: 1}")
  let assert Ok(b) = reference.of("{a: 1}")
  let assert Ok(c) = reference.of("{a: 2}")
  a |> should.equal(b)
  should.be_true(a != c)
  should.be_true(string.starts_with(a, "baguqeera"))
}
