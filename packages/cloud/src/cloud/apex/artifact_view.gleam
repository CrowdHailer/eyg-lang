import cloud/compute/artifact
import gleam/bit_array
import gleam/bytes_tree
import gleam/http/request
import gleam/http/response
import howdy/content
import lustre/attribute as a
import lustre/element
import lustre/element/html as h

const policy =
  "sandbox allow-scripts; default-src 'none'; frame-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; base-uri 'none'; form-action 'none'"

// Keep the frame inert until sandbox support has been checked. Publisher
// bytes are data on the template and never part of the bootstrap script.
const bootstrap =
  "
const template = document.querySelector('template');
const frame = template.content.querySelector('iframe');
if ('sandbox' in frame && 'srcdoc' in frame && 'TextDecoder' in window) {
  const bytes = Uint8Array.from(atob(template.dataset.source), c => c.charCodeAt(0));
  frame.srcdoc = new TextDecoder().decode(bytes);
  document.body.replaceChildren(frame);
}"

fn viewer(bytes) {
  h.html([], [
    h.head([], [
      h.meta([a.charset("utf-8")]),
      h.title([], "Artifact"),
      h.style(
        [],
        "body{margin:0}iframe{display:block;width:100%;height:100vh;border:0}",
      ),
    ]),
    h.body([], [
      h.text("This browser cannot display sandboxed artifacts."),
      h.template([a.data("source", bit_array.base64_encode(bytes, True))], [
        h.iframe([
          a.title("Artifact"),
          a.attribute("sandbox", "allow-scripts"),
          a.attribute("referrerpolicy", "no-referrer"),
        ]),
      ]),
      h.script([], bootstrap),
    ]),
  ])
  |> element.to_document_string
  |> content.Text
  |> serve("text/html; charset=utf-8", policy)
}

pub fn render(request, file) {
  case file {
    artifact.Page(bytes) -> viewer(bytes)
    artifact.Svg(bytes) ->
      case request.get_header(request, "sec-fetch-dest") {
        Ok("image") -> asset("image/svg+xml", bytes)
        _ -> viewer(bytes)
      }
    // An opaque frame makes cross-site requests. Cloud script imports,
    // workers and direct visits must never get an executable script type.
    artifact.Script(bytes) ->
      case
        request.get_header(request, "sec-fetch-dest"),
        request.get_header(request, "sec-fetch-site")
      {
        Ok("script"), Ok("cross-site") -> {
          // Module scripts are fetched with CORS from the opaque frame.
          asset("text/javascript; charset=utf-8", bytes)
          |> response.set_header("access-control-allow-origin", "*")
        }
        _, _ -> asset("text/plain; charset=utf-8", bytes)
      }
    artifact.Asset(media_type, bytes) -> asset(media_type, bytes)
  }
}

fn asset(media_type, bytes) {
  content.Bytes(bytes_tree.from_bit_array(bytes))
  |> serve(media_type, "sandbox; default-src 'none'")
}

fn serve(body, media_type, policy) {
  response.new(200)
  |> response.set_body(body)
  |> response.set_header("content-type", media_type)
  |> response.set_header("content-security-policy", policy)
  |> response.set_header("x-content-type-options", "nosniff")
  |> response.set_header("cross-origin-opener-policy", "same-origin")
  |> response.set_header("referrer-policy", "no-referrer")
  |> response.set_header("vary", "Sec-Fetch-Dest, Sec-Fetch-Site")
  |> response.set_header("cache-control", "no-store")
}
