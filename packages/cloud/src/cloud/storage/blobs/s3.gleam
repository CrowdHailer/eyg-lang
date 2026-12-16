import bucket
import bucket/get_object
import bucket/list_objects
import bucket/put_object
import cloud/app/config
import gleam/httpc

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

pub fn put(config: config.S3Bucket, key: String, bytes: BitArray) {
  let request =
    put_object.request(config.bucket, key, bytes)
    |> put_object.build(config.credentials)
  sent(request, put_object.response)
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
