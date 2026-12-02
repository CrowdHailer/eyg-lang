//// The client is a terminal interface that runs in the browser and only uses the API.
//// It is the `cloud_client` package compiled to JavaScript, copied to `priv/client` when the service is built,
//// see `CONTRIBUTING.md`. The page loads its modules from `/client/`.

import cloud/apex/api
import gleam/bytes_tree
import gleam/erlang/application
import gleam/http/response
import gleam/list
import gleam/result
import gleam/string
import howdy/content
import simplifile

const page_html =
  "<!doctype html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">
<title>EYG cloud</title>
<style>
html { -webkit-text-size-adjust: 100%; text-size-adjust: 100%; }
body { margin: 0; background: #181818; }
</style>
</head>
<body>
<div id=\"app\"></div>
<script type=\"module\">
import { main } from \"/client/cloud_client/cloud_client.mjs\";
main();
</script>
</body>
</html>
"

pub fn page() {
  response.new(200)
  |> response.set_header("content-type", "text/html; charset=utf-8")
  |> response.set_body(content.Text(page_html))
}

/// A module of the compiled client.
pub fn asset(path: List(String)) {
  let file = {
    use Nil <- result.try(case list.contains(path, "..") {
      True -> Error(Nil)
      False -> Ok(Nil)
    })
    use priv <- result.try(application.priv_directory("cloud"))
    simplifile.read_bits(priv <> "/client/" <> string.join(path, "/"))
    |> result.replace_error(Nil)
  }
  case file {
    Ok(bytes) ->
      response.new(200)
      |> response.set_header("content-type", content_type(path))
      |> response.set_body(content.Bytes(bytes_tree.from_bit_array(bytes)))
    Error(Nil) -> api.status(404)
  }
}

fn content_type(path) {
  case list.last(path) |> result.unwrap("") |> string.split(".") |> list.last {
    Ok("mjs") | Ok("js") -> "text/javascript; charset=utf-8"
    Ok("css") -> "text/css; charset=utf-8"
    Ok("json") -> "application/json"
    _ -> "application/octet-stream"
  }
}
