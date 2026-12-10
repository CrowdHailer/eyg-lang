import cloud/apex/api/client
import cloud/apex/artifacts
import cloud/apex/context as apex
import cloud/compute
import cloud/helpers
import cloud/storage
import gleam/http/response

pub fn read_a_page_by_its_box_and_root_test() {
  let context = helpers.apex_context()
  let #(_token, organisation) = helpers.member(context.conn)
  let storage = apex.storage(context, organisation)
  let assert Ok(box) = compute.create_named_box(storage, "home")
  let assert Ok(compute.Pointer(id: terminal, sequence:)) =
    compute.attach_terminal(storage, box)
  let assert Ok(compute.Ran(outcome: Ok(_), ..)) =
    compute.run_code(
      context.terminals,
      storage,
      terminal,
      sequence,
      "perform WriteFile({path: \"/page.html\", contents: !string_to_binary(\"<p>hi</p>\")})",
    )
  let assert Ok([revision]) = storage.get_box_revisions(storage, box)
  // No token is needed.
  let page =
    client.read_artifact_operation(box, revision.root, "/page.html")
    |> helpers.dispatch(context)
  assert 200 == page.status
  assert <<"<p>hi</p>">> == page.body
  assert Ok("sandbox allow-scripts")
    == response.get_header(page, "content-security-policy")
  let missing =
    client.read_artifact_operation(box, revision.root, "/missing")
    |> helpers.dispatch(context)
  assert 404 == missing.status
}

pub fn content_type_test() {
  assert "text/html; charset=utf-8" == artifacts.content_type("/a/index.HTML")
  assert "image/svg+xml" == artifacts.content_type("/logo.svg")
  assert "text/plain; charset=utf-8" == artifacts.content_type("/Makefile")
  assert "text/plain; charset=utf-8" == artifacts.content_type("/main.eyg")
}
