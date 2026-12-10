import cloud/compute/trace.{Span}
import cloud/storage/data/terminals
import gleam/bit_array
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import multiformats/cid/v1
import multiformats/hashes

pub fn spans_from_events_test() {
  let get =
    request.new() |> request.set_host("example.com") |> request.set_body(<<>>)
  let post = request.set_method(get, http.Post)
  let ok = response.new(200) |> response.set_body(<<>>)
  let timeline = [
    #(10, terminals.CodeSubmitted(0, "a")),
    #(12, terminals.CheckpointCommitted(root(), 0, terminals.Fetch(get))),
    #(20, terminals.Resumed(0, Ok(ok))),
    #(
      22,
      terminals.CheckpointCommitted(root(), 0, terminals.Concluded(Ok("1"))),
    ),
    #(30, terminals.CodeSubmitted(0, "b")),
    #(32, terminals.CheckpointCommitted(root(), 0, terminals.Fetch(post))),
  ]
  let assert [terminal, a, request_a, b, request_b] = trace.spans("s", timeline)
  assert Span(..terminal, id: "")
    == Span("", None, "terminal", False, 10, 32, [#("terminal.id", "s")], None)
  assert Some(terminal.id) == a.parent
  assert #("run", 10, 22, None, [#("eyg.code", "a")])
    == #(a.name, a.start, a.end, a.error, a.attributes)
  assert Some(a.id) == request_a.parent
  assert #("GET", True, 12, 20, None)
    == #(
      request_a.name,
      request_a.client,
      request_a.start,
      request_a.end,
      request_a.error,
    )
  assert list.contains(request_a.attributes, #(
    "http.response.status_code",
    "200",
  ))
  assert list.contains(request_a.attributes, #(
    "url.full",
    "https://example.com",
  ))
  assert #(30, 32, Some("unfinished")) == #(b.start, b.end, b.error)
  // The request was never answered, the terminal stopped while waiting.
  assert Some(b.id) == request_b.parent
  assert #("POST", Some("no response was recorded"))
    == #(request_b.name, request_b.error)
  assert list.unique([terminal.id, a.id, request_a.id, b.id, request_b.id])
    |> list.length
    == 5
}

pub fn halted_code_test() {
  let get =
    request.new() |> request.set_host("example.com") |> request.set_body(<<>>)
  let timeline = [
    #(10, terminals.CodeSubmitted(0, "a")),
    #(12, terminals.CheckpointCommitted(root(), 0, terminals.Fetch(get))),
    #(15, terminals.Halted),
  ]
  let assert [_, run, _] = trace.spans("s", timeline)
  assert #(15, Some("halted")) == #(run.end, run.error)
}

pub fn rejected_code_test() {
  let timeline = [
    #(10, terminals.CodeSubmitted(0, "a")),
    #(
      12,
      terminals.CheckpointRejected(
        root(),
        3,
        "conflict",
        terminals.Concluded(Ok("1")),
      ),
    ),
  ]
  let assert [_, run] = trace.spans("s", timeline)
  assert #(12, Some("conflict")) == #(run.end, run.error)
}

// The files are not part of a span.
fn root() {
  v1.Cid(0, hashes.Multihash(hashes.Sha256, bit_array.from_string("root")))
}

pub fn no_events_no_spans_test() {
  assert [] == trace.spans("s", [])
}
