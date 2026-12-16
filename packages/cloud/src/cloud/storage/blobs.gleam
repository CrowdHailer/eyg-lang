import bucket/get_object
import cloud/app/config
import cloud/storage/blobs/s3
import gleam/result
import gleam/string
import multiformats/cid/v1
import unixfs/mfs

pub opaque type Store {
  Store(bucket: config.S3Bucket, prefix: String)
}

pub fn new(bucket: config.S3Bucket, organisation: String) -> Store {
  Store(bucket:, prefix: "organisation/" <> organisation <> "/blobs/")
}

pub fn run(store: Store, effect: mfs.Effect(a)) -> Result(a, String) {
  case effect {
    mfs.Done(value) -> Ok(value)
    mfs.Get(cid, resume) -> {
      use found <- result.try(
        s3.get(store.bucket, store.prefix <> v1.to_string(cid))
        |> result.map_error(string.inspect),
      )
      case found {
        get_object.Found(bytes) -> {
          use entry <- result.try(
            mfs.decode(cid, bytes)
            |> result.replace_error(
              "Invalid file system block " <> v1.to_string(cid),
            ),
          )
          run(store, resume(entry))
        }
        get_object.NotFound -> Error("not found")
      }
    }
    mfs.Put(entry, resume) -> {
      let stored = mfs.identify(entry)
      use _ <- result.try(
        s3.put(
          store.bucket,
          store.prefix <> v1.to_string(stored.cid),
          mfs.encode(entry),
        )
        |> result.map_error(string.inspect),
      )
      run(store, resume(stored))
    }
  }
}
