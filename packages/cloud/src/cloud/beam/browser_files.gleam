//// BrowserFile is private to the trusted EYG driver. ChromeDriver's owner
//// creates and removes the private uploads and downloads directories.

import eyg/interpreter/cast
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/bit_array
import gleam/bool
import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import simplifile
import touch_grass/source
import youid/uuid

const limit = 4_194_304

const too_large = "Browser file exceeds 4 MiB"

type TimeUnit {
  Millisecond
}

@external(erlang, "erlang", "monotonic_time")
fn monotonic_time(unit: TimeUnit) -> Int

pub fn perform(
  dir: String,
  label: String,
  input: state.Value(source.Location),
) -> Result(state.Value(source.Location), String) {
  case label {
    "BrowserFile" -> {
      let outcome = case input {
        v.Tagged("Upload", data) -> {
          use directory <- result.try(directory_for(dir, "uploads"))
          upload(directory, data)
        }
        v.Tagged("PrepareDownload", v.Integer(id)) -> {
          use parent <- result.try(directory_for(dir, "downloads"))
          let folder = parent <> "/" <> int.to_string(id)
          use Nil <- result.try(
            simplifile.create_directory(folder)
            |> result.map_error(simplifile.describe_error),
          )
          file_record(folder, <<>>)
        }
        v.Tagged("Download", v.Integer(id)) -> {
          use directory <- result.try(directory_for(
            dir,
            "downloads/" <> int.to_string(id),
          ))
          download(directory, monotonic_time(Millisecond) + 12_000)
        }
        v.Tagged("Screenshot", v.String(encoded)) -> screenshot(encoded)
        _ -> Error("Invalid browser file request")
      }
      case outcome {
        Ok(value) -> Ok(v.ok(value))
        Error(reason) -> Ok(v.error(v.String(reason)))
      }
    }
    _ -> Error("Unhandled browser driver effect " <> label)
  }
}

fn valid_name(name: String) -> Result(Nil, String) {
  let bytes = bit_array.from_string(name)
  case
    name == ""
    || name == "."
    || name == ".."
    || bit_array.byte_size(bytes) > 255
    || unsafe_byte(bytes)
  {
    True -> Error("Expected a file name without a path")
    False -> Ok(Nil)
  }
}

fn unsafe_byte(bytes) {
  case bytes {
    <<byte, rest:bits>> ->
      byte < 32 || byte == 127 || byte == 47 || byte == 92 || unsafe_byte(rest)
    _ -> False
  }
}

fn directory_for(dir, subdir) {
  let path = dir <> "/" <> subdir
  use info <- result.try(
    simplifile.link_info(path) |> result.map_error(simplifile.describe_error),
  )
  case
    string.starts_with(path, "/")
    && simplifile.file_info_type(info) == simplifile.Directory
  {
    True -> Ok(path)
    False -> Error("Expected a private browser directory")
  }
}

fn upload(directory, data) {
  use name <- result.try(
    cast.field("name", cast.as_string, data)
    |> result.replace_error("Invalid upload name"),
  )
  use Nil <- result.try(valid_name(name))
  use content <- result.try(
    cast.field("content", cast.as_binary, data)
    |> result.replace_error("Invalid upload content"),
  )
  use <- bool.guard(bit_array.byte_size(content) > limit, Error(too_large))
  // Preserve earlier inputs even if another upload uses the same filename.
  let folder = directory <> "/" <> uuid.v4_string()
  use Nil <- result.try(
    simplifile.create_directory(folder)
    |> result.map_error(simplifile.describe_error),
  )
  let path = folder <> "/" <> name
  use Nil <- result.try(
    simplifile.write_bits(path, content)
    |> result.map_error(simplifile.describe_error),
  )
  file_record(path, <<>>)
}

fn download(directory, deadline) {
  use names <- result.try(
    simplifile.read_directory(directory)
    |> result.map_error(simplifile.describe_error),
  )
  let ready =
    list.find(names, fn(name) {
      !string.ends_with(name, ".crdownload")
      && !string.starts_with(name, ".org.chromium.Chromium.")
    })
  case ready {
    Ok(name) -> {
      use Nil <- result.try(valid_name(name))
      let path = directory <> "/" <> name
      use info <- result.try(
        simplifile.link_info(path)
        |> result.map_error(simplifile.describe_error),
      )
      use <- bool.guard(
        simplifile.file_info_type(info) != simplifile.File || info.nlinks != 1,
        Error("Expected a regular browser download"),
      )
      let file = case info.size > limit {
        True -> Error(too_large)
        False ->
          simplifile.read_bits(path)
          |> result.map_error(simplifile.describe_error)
      }
      use Nil <- result.try(
        simplifile.delete_file(path)
        |> result.map_error(simplifile.describe_error),
      )
      result.try(file, file_record(name, _))
    }
    Error(Nil) -> {
      let remaining = deadline - monotonic_time(Millisecond)
      use <- bool.guard(remaining <= 0, Error("Download timed out"))
      process.sleep(int.min(remaining, 50))
      download(directory, deadline)
    }
  }
}

fn screenshot(encoded) {
  let max_encoded = { { limit + 2 } / 3 } * 4
  use <- bool.guard(
    bit_array.byte_size(bit_array.from_string(encoded)) > max_encoded,
    Error(too_large),
  )
  use bytes <- result.try(
    bit_array.base64_decode(encoded)
    |> result.replace_error("Invalid screenshot encoding"),
  )
  file_record("screenshot.png", bytes)
}

fn file_record(name, content) {
  use <- bool.guard(bit_array.byte_size(content) > limit, Error(too_large))
  Ok(
    v.Record(
      dict.from_list([
        #("name", v.String(name)),
        #("content", v.Binary(content)),
      ]),
    ),
  )
}
