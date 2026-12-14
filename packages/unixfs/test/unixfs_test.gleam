import eyg/ir/car
import gleam/crypto
import gleam/list
import gleeunit
import multiformats/cid/v1
import multiformats/hashes
import simplifile
import unixfs
import unixfs/mfs
import unixfs/protobuf

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn dir_with_files_test() {
  let assert Ok(bytes) =
    simplifile.read_bits("test/fixtures/dir-with-files.car")
  let assert Ok(car) = car.decode(bytes)
  let root = "bafybeihchr7vmgjaasntayyatmp5sv6xza57iy2h4xj7g46bpjij6yhrmy"
  let assert Ok(#(root, _)) = v1.from_string(root)
  let assert Ok(dir) = list.key_find(car.blocks, root)
  let assert Ok(dir) = unixfs.decode_directory(dir)
  assert ["ascii-copy.txt", "ascii.txt", "hello.txt", "multiblock.txt"]
    == list.map(dir, fn(item) { mfs.segment_to_string(item.name) })
  let assert Ok(block) = unixfs.encode_directory(dir)
  assert root == cid_from_block(block)
  assert root == mfs.identify(mfs.Directory(dir)).cid
}

pub fn cid_from_block(bytes: BitArray) -> v1.Cid {
  let digest = crypto.hash(crypto.Sha256, bytes)
  v1.Cid(unixfs.dag_pb_code, hashes.Multihash(hashes.Sha256, digest))
}

pub fn entries_round_trip_as_blocks_test() {
  let file = mfs.File(<<"hello">>)
  let stored = mfs.identify(file)
  assert Ok(file) == mfs.decode(stored.cid, mfs.encode(file))

  let assert Ok(name) = mfs.segment("a.txt")
  let directory = mfs.Directory([unixfs.Link(stored.cid, name, stored.size)])
  let stored = mfs.identify(directory)
  assert Ok(directory) == mfs.decode(stored.cid, mfs.encode(directory))
}

pub fn directory_decoder_rejects_invalid_entry_names_test() {
  let file = mfs.identify(mfs.File(<<"hello">>))
  let assert Ok(cid) = protobuf.bytes_field(1, v1.to_bytes(file.cid))
  let assert Ok(size) = protobuf.varint_field(3, file.size)
  let assert Ok(data) = protobuf.bytes_field(1, <<8, 1>>)
  list.each([<<"a/b">>, <<"..">>, <<255>>], fn(name) {
    let assert Ok(name) = protobuf.bytes_field(2, name)
    let assert Ok(link) =
      protobuf.bytes_field(2, <<cid:bits, name:bits, size:bits>>)
    assert Error(Nil) == unixfs.decode_directory(<<link:bits, data:bits>>)
  })
}
