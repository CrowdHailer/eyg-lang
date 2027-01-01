import eyg/sdk
import eyg/sdk/protocol
import gleam/json
import gleam/list
import gleam/string
import loam/sandbox

fn server() {
  protocol.new(sdk.new("/project"))
}

/// Send messages one after the other, returning the last replies.
fn send(server, messages) {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_cwd("/project")
    |> sandbox.with_file("/project/a.eyg", "import \"./b.eyg\"")
    |> sandbox.with_file("/project/b.eyg", "7")
  let #(server, _, replies) =
    list.fold(messages, #(server, sandbox, []), fn(acc, message) {
      let #(server, sandbox, _) = acc
      let assert #(sandbox.Returned(#(server, replies)), sandbox) =
        sandbox.run(protocol.handle(server, message), sandbox)
      #(server, sandbox, list.map(replies, json.to_string))
    })
  #(server, replies)
}

fn request(method, params) {
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\""
  <> method
  <> "\",\"params\":"
  <> params
  <> "}"
}

fn code(code, rest) {
  "{\"code\":" <> json.to_string(json.string(code)) <> rest <> "}"
}

fn result(fields) {
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":" <> fields <> "}"
}

pub fn run_and_check_test() {
  let #(server, replies) =
    send(server(), [request("run", code("!int_add(1, 2)", ""))])
  assert [result("{\"value\":3}")] == replies
  let #(_, replies) = send(server, [request("check", code("!int_add(1)", ""))])
  assert [result("{\"type\":\"(Integer) -> Integer\"}")] == replies
}

pub fn run_a_path_test() {
  let #(_, replies) = send(server(), [request("run", "{\"path\":\"a.eyg\"}")])
  assert [result("{\"value\":7}")] == replies
}

pub fn failures_have_a_kind_test() {
  let kinds = [
    #(code("let", ""), "syntax"),
    #(code("!int_add(1, \"\")", ""), "type"),
    #(code("!int_add(1, \"\")", ",\"check\":false"), "runtime"),
    #(
      code("!fix((self, x) -> { self(x) })(1)", ",\"fuel\":1000"),
      "out_of_fuel",
    ),
  ]
  list.each(kinds, fn(kind) {
    let #(_, replies) = send(server(), [request("run", kind.0)])
    let assert [reply] = replies
    assert string.contains(reply, "{\"kind\":\"" <> kind.1 <> "\"")
  })
}

pub fn the_client_answers_effects_test() {
  let program =
    code("perform Env(\"HOME\")", ",\"effects\":{\"Env\":\"client\"}")
  let #(server, replies) = send(server(), [request("run", program)])
  assert [
      "{\"jsonrpc\":\"2.0\",\"id\":\"perform-1\",\"method\":\"perform\",\"params\":{\"label\":\"Env\",\"input\":\"HOME\"}}",
    ]
    == replies
  assert 1 == protocol.waiting(server)

  // The client can use the server before it replies.
  let #(server, replies) = send(server, [request("run", code("1", ""))])
  assert [result("{\"value\":1}")] == replies

  let answer =
    "{\"jsonrpc\":\"2.0\",\"id\":\"perform-1\",\"result\":{\"value\":{\"$tag\":\"Some\",\"value\":\"/root\"}}}"
  let #(server, replies) = send(server, [answer])
  assert [result("{\"value\":{\"$tag\":\"Some\",\"value\":\"/root\"}}")]
    == replies
  assert 0 == protocol.waiting(server)
}

pub fn effects_not_listed_are_unavailable_test() {
  let program = code("perform Now({})", ",\"effects\":{}")
  let #(_, replies) = send(server(), [request("run", program)])
  let assert [reply] = replies
  assert string.contains(reply, "unhandled effect Now")
}

pub fn the_computer_answers_by_default_test() {
  let #(_, replies) =
    send(server(), [request("run", code("perform Now({})", ""))])
  assert [result("{\"value\":0}")] == replies
}

pub fn call_a_returned_function_test() {
  let #(_, replies) =
    send(server(), [
      request("run", code("(x) -> { !int_add(x, 1) }", "")),
      request("call", "{\"function\":{\"$function\":1},\"arguments\":[41]}"),
    ])
  assert [result("{\"value\":42}")] == replies
}

pub fn invalid_messages_test() {
  let messages = [
    #("nonsense", "-32700"),
    #(request("dance", "{}"), "-32601"),
    #(request("run", "{}"), "-32602"),
    #("{\"jsonrpc\":\"2.0\",\"id\":\"perform-9\",\"result\":{}}", "-32600"),
  ]
  list.each(messages, fn(message) {
    let #(_, replies) = send(server(), [message.0])
    let assert [reply] = replies
    assert string.contains(reply, "\"code\":" <> message.1)
  })
}

pub fn an_invalid_answer_can_be_sent_again_test() {
  let program = code("perform Env(\"A\")", ",\"effects\":{\"Env\":\"client\"}")
  let reply = fn(value) {
    "{\"id\":\"perform-1\",\"result\":{\"value\":" <> value <> "}}"
  }
  let #(server, replies) =
    send(server(), [request("run", program), reply("null")])
  let assert [error] = replies
  assert string.contains(error, "-32602")
  let #(_, replies) = send(server, [reply("5")])
  assert [result("{\"value\":5}")] == replies
}

pub fn output_goes_to_the_client_test() {
  let program = code("perform StandardOut(\"hi\")", "")
  let #(_, replies) = send(server(), [request("run", program)])
  let assert [ask] = replies
  assert string.contains(ask, "\"label\":\"StandardOut\"")
}
