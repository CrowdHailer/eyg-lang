import cloud/apex/artifacts
import cloud/compute/box
import cloud/helpers
import cloud/terminal_helpers
import gleam/http
import gleam/http/response
import howdy/testing as simulate
import multiformats/cid/v1

pub fn read_a_page_by_its_box_and_root_test() {
  let member = helpers.member()
  let context = member.compute
  let terminal = terminal_helpers.terminal(context)
  let assert Ok(#(Ok(_), [])) =
    terminal_helpers.run(
      context,
      terminal,
      "perform WriteFile({path: \"/page.html\", contents: !string_to_binary(\"<p>hi</p>\")})",
    )
  let assert Ok(home) = box.latest(context.storage, terminal.box)
  let root = v1.to_string(home.root)
  let page =
    simulate.request(
      http.Get,
      "/artifacts/" <> terminal.box <> "/" <> root <> "/page.html",
    )
    |> helpers.send(member)
  assert 200 == page.status
  assert "<p>hi</p>" == simulate.text(page)
  assert Ok("sandbox allow-scripts")
    == response.get_header(page, "content-security-policy")
  let missing =
    simulate.request(
      http.Get,
      "/artifacts/" <> terminal.box <> "/" <> root <> "/missing",
    )
    |> helpers.send(member)
  assert 404 == missing.status
}

pub fn content_type_test() {
  assert "text/html; charset=utf-8" == artifacts.content_type("/a/index.HTML")
  assert "image/svg+xml" == artifacts.content_type("/logo.svg")
  assert "text/plain; charset=utf-8" == artifacts.content_type("/Makefile")
  assert "text/plain; charset=utf-8" == artifacts.content_type("/main.eyg")
}
