import bucket
import bucket/get_object
import bucket/list_objects
import bucket/put_object
import cloud/config
import gleam/httpc
import gleam/result
import gleam/string
import multiformats/cid/v1
import unixfs/mfs

pub type Error {
  HttpError(httpc.HttpError)
  BucketError(bucket.BucketError)
}

pub fn list(config: config.S3Bucket) {
  let request =
    list_objects.request(config.bucket)
    |> list_objects.build(config.credentials)
  sent(request, list_objects.response)
}

pub fn get(config: config.S3Bucket, key: String) {
  let request =
    get_object.request(config.bucket, key)
    |> get_object.build(config.credentials)
  sent(request, get_object.response)
}

fn put(config: config.S3Bucket, key: String, bytes: BitArray) {
  let request =
    put_object.request(config.bucket, key, bytes)
    |> put_object.build(config.credentials)
  sent(request, put_object.response)
}

pub fn run(effect, config, organisation) {
  case effect {
    mfs.Done(value) -> Ok(value)
    mfs.Get(cid, resume) -> {
      use found <- result.try(
        get(config, key(organisation, cid)) |> result.map_error(describe_reason),
      )
      case found {
        get_object.Found(bytes) -> {
          use entry <- result.try(
            mfs.decode(cid, bytes)
            |> result.replace_error(
              "Invalid file system block " <> v1.to_string(cid),
            ),
          )
          run(resume(entry), config, organisation)
        }
        get_object.NotFound -> Error("not found")
      }
    }
    mfs.Put(entry, resume) -> {
      let stored = mfs.identify(entry)
      use _ <- result.try(
        put(config, key(organisation, stored.cid), mfs.encode(entry))
        |> result.map_error(describe_reason),
      )
      run(resume(stored), config, organisation)
    }
  }
}

/// key for an organisation.
/// 
/// Organisation is a generated ID and will not contain "/"
fn key(organisation, cid) {
  "organisation/" <> organisation <> "/blobs/" <> v1.to_string(cid)
}

fn sent(request, decode_response) {
  case httpc.send_bits(request) {
    Ok(response) ->
      case decode_response(response) {
        Ok(response) -> Ok(response)
        Error(reason) -> Error(BucketError(reason))
      }
    Error(reason) -> Error(HttpError(reason))
  }
}

pub fn describe_reason(reason) {
  string.inspect(reason)
}
