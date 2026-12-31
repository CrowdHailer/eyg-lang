//// The common wire format of eyg-wasi-run. A host supplies a complete
//// length-delimited packet and the location of the guest root in its tree.

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import multiformats/cid/v1
import multiformats/hashes
import unixfs
import unixfs/changes
import unixfs/mfs

pub type Message {
  Get(v1.Cid)
  Put(mfs.Entry)
  Directory(v1.Cid)
  Check(changes.FileEffect)
  Stdout(BitArray)
  Stderr(BitArray)
  Exit(Int)
  Stopped(String)
}

pub fn decode(
  packet: BitArray,
  mount: List(mfs.Segment),
) -> Result(Message, String) {
  case packet {
    <<"G", bytes:bits>> -> result.map(cid(bytes), Get)
    <<"D", bytes:bits>> -> result.map(cid(bytes), Directory)
    <<"P", 0x55, block:bits>> -> Ok(Put(mfs.File(block)))
    <<"P", 0x70, block:bits>> -> {
      use links <- result.map(
        unixfs.decode_directory(block)
        |> result.replace_error("eyg-wasi-run sent an invalid directory"),
      )
      Put(mfs.Directory(links))
    }
    <<"C", "r", 0:16, size:48, bytes:bits>> -> {
      use path <- result.map(path(mount, bytes))
      Check(changes.ReadFile(path:, size:))
    }
    <<"C", "d", bytes:bits>> -> {
      use path <- result.map(path(mount, bytes))
      Check(changes.ReadDirectory(path:))
    }
    <<"Cw", length:16, name:bytes-size(length), contents:bits>> -> {
      use path <- result.map(child(mount, name))
      Check(changes.WriteFile(path:, contents:))
    }
    <<"Cm", bytes:bits>> -> {
      use path <- result.map(child(mount, bytes))
      Check(changes.MakeDirectory(path:))
    }
    <<"Cx", bytes:bits>> -> {
      use path <- result.map(child(mount, bytes))
      Check(changes.DeleteFile(path:))
    }
    <<"O", bytes:bits>> -> Ok(Stdout(bytes))
    <<"E", bytes:bits>> -> Ok(Stderr(bytes))
    <<"R", bytes:bits>> ->
      case bit_array.to_string(bytes) {
        Ok("exit " <> status) ->
          int.parse(status)
          |> result.map(Exit)
          |> result.replace_error("invalid exit code")
        Ok("out-of-fuel") -> Ok(Stopped("out of fuel"))
        Ok("trap " <> reason) -> Ok(Stopped("trap: " <> reason))
        Ok("mount-error " <> reason) ->
          Ok(Stopped("Cannot mount WASI directory: " <> reason))
        Ok("invalid-module " <> reason) ->
          Ok(Stopped("invalid WebAssembly module: " <> reason))
        _ -> Error("eyg-wasi-run sent an invalid outcome")
      }
    _ -> Error("eyg-wasi-run sent an unknown frame")
  }
}

fn cid(bytes) {
  case bytes {
    <<1, codec, 0x12, 32, digest:bytes-size(32)>>
      if codec == unixfs.raw_code || codec == unixfs.dag_pb_code
    -> Ok(v1.Cid(codec, hashes.Multihash(hashes.Sha256, digest)))
    _ -> Error("eyg-wasi-run sent an invalid CID")
  }
}

// No mutation can replace or remove the mount itself.
fn child(mount, bytes) {
  case bytes {
    <<>> -> Error("eyg-wasi-run requested a change to the mount")
    _ -> path(mount, bytes)
  }
}

// The guest root is the empty path. Every other path must consist of
// ordinary relative names, so policy checks cannot escape the mount.
fn path(mount, bytes) {
  use text <- result.try(
    bit_array.to_string(bytes)
    |> result.replace_error("eyg-wasi-run sent an invalid path"),
  )
  case text {
    "" -> Ok(mfs.path_to_string(mount))
    _ -> {
      use names <- result.map(
        list.try_map(string.split(text, "/"), unixfs.segment)
        |> result.replace_error("eyg-wasi-run sent an invalid path"),
      )
      mfs.path_to_string(list.append(mount, names))
    }
  }
}
