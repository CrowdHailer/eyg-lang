import cloud/beam/box_session
import cloud/box/browser
import gleam/bit_array
import gleam/dynamic/decode
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/option.{type Option, None}
import multiformats/cid/v1
import pog

pub fn for_box(organisation: String, box_id: String) -> pog.Query(String) {
  "SELECT entity_id FROM organisation_events
WHERE organisation = $1 AND entity_type = 'terminal' AND kind = 'attached'
AND payload ->> 'box_id' = $2
ORDER BY seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

pub fn history(
  organisation: String,
  terminal_id: String,
) -> pog.Query(#(Int, Event)) {
  "SELECT seq, kind, payload::TEXT FROM organisation_events
WHERE organisation = $1 AND entity_type = 'terminal' AND entity_id = $2
ORDER BY seq"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(terminal_id))
  |> pog.returning({
    use seq <- decode.field(0, decode.int)
    use kind <- decode.field(1, decode.string)
    use event <- decode.field(2, {
      use json <- decode.then(decode.string)

      case json.parse(json, event_decoder(kind)) {
        Ok(event) -> decode.success(event)
        Error(_) -> decode.failure(Attached(""), "")
      }
    })
    decode.success(#(seq, event))
  })
}

/// next is the follow up after a segment is committed.
/// Follow up is some Action (can also be called a plan)
pub type Event {
  Attached(box_id: String)
  // TODO source should be commited as AST because that is stable
  CodeSubmitted(base: Option(Int), code: String)
  CheckpointCommitted(root: Option(v1.Cid), merged: Option(Int), next: Next)
  Completed(base: Option(Int), receipt: Receipt)
  Halted
}

pub type Receipt {
  Fetched(Result(response.Response(BitArray), String))
  Slept
  // Never persist page content, screenshots or credentials as receipts.
  SessionResult(Result(browser.Value, String))
}

pub fn event_kind(event: Event) {
  case event {
    Attached(..) -> "attached"
    CodeSubmitted(..) -> "code_submitted"
    CheckpointCommitted(..) -> "checkpoint_committed"
    Completed(..) -> "completed"
    Halted -> "halted"
  }
}

pub fn event_to_json(event: Event) {
  case event {
    Attached(box_id:) -> json.object([#("box_id", json.string(box_id))])
    CodeSubmitted(base:, code:) ->
      json.object([
        #("base", json.nullable(base, json.int)),
        #("code", json.string(code)),
      ])
    CheckpointCommitted(root:, merged:, next:) ->
      json.object([
        #("merged", json.nullable(merged, json.int)),
        #("root", json.nullable(root, fn(r) { json.string(v1.to_string(r)) })),
        #("next", next_to_json(next)),
      ])
    Completed(base:, receipt:) ->
      json.object([
        #("base", json.nullable(base, json.int)),
        #("receipt", receipt_to_json(receipt)),
      ])
    Halted -> json.object([])
  }
}

fn receipt_to_json(receipt: Receipt) -> json.Json {
  let #(key, data) = case receipt {
    Fetched(result) -> #("fetched", {
      let #(key, rest) = case result {
        Ok(response) -> #("ok", [#("value", response_json(response))])
        Error(reason) -> #("error", [#("reason", json.string(reason))])
      }
      json.object([#("key", json.string(key)), #("data", json.object(rest))])
    })
    Slept -> #("slept", json.object([]))
    SessionResult(_) -> #("session_result", json.object([]))
  }
  json.object([#("key", json.string(key)), #("data", data)])
}

fn receipt_decoder() -> decode.Decoder(Receipt) {
  use key <- decode.field("key", decode.string)
  decode.field(
    "data",
    case key {
      "fetched" -> decode.map(fetch_result_decoder(), Fetched)
      "slept" -> decode.success(Slept)
      "browsed" | "session_result" ->
        decode.success(SessionResult(Error("Box session closed")))
      _ -> decode.failure(Slept, "receipt key")
    },
    decode.success,
  )
}

fn fetch_result_decoder() {
  use key <- decode.field("key", decode.string)
  decode.field(
    "data",
    case key {
      "ok" -> {
        use value <- decode.field("value", response_decoder())
        decode.success(Ok(value))
      }
      "error" -> {
        use reason <- decode.field("reason", decode.string)
        decode.success(Error(reason))
      }
      _ -> decode.failure(Error(""), "response key")
    },
    decode.success,
  )
}

pub type Next {
  Pending(Action)
  Concluded(Result(String, String))
}

// Marker
pub type Action {
  Fetch(request: request.Request(BitArray))
  Sleep(milliseconds: Int)
  // Only the live task has the request. A replay must never repeat a click.
  SessionCommand(request: Option(box_session.Request))
}

pub fn next_to_json(next: Next) {
  let #(key, rest) = case next {
    Pending(Fetch(..)) -> #("fetch", [])
    Pending(SessionCommand(_)) -> #("session", [])
    Pending(Sleep(milliseconds)) -> #("sleep", [
      #("milliseconds", json.int(milliseconds)),
    ])
    Concluded(result) -> #("concluded", {
      let #(key, rest) = case result {
        Ok(value) -> #("ok", [#("value", json.string(value))])
        Error(reason) -> #("error", [#("reason", json.string(reason))])
      }
      [#("key", json.string(key)), #("data", json.object(rest))]
    })
  }
  json.object([#("key", json.string(key)), #("data", json.object(rest))])
}

fn next_decoder() {
  use key <- decode.field("key", decode.string)
  decode.field(
    "data",
    {
      case key {
        "browser" | "session" -> decode.success(Pending(SessionCommand(None)))
        "fetch" ->
          decode.success(
            // The dummy request is built because it should always return with a network error and so is not needed.
            // It is beneficial to not commit requests as the header might include secrets.
            // However this dummy value only works because a restore always returns network error.
            // It does make sense to use the same Action type at creation and restore
            Pending(Fetch(request.new() |> request.set_body(<<>>))),
          )
        "sleep" -> {
          use milliseconds <- decode.field("milliseconds", decode.int)
          decode.success(Pending(Sleep(milliseconds)))
        }
        "concluded" -> {
          use key <- decode.field("key", decode.string)
          decode.field(
            "data",
            {
              case key {
                "ok" -> {
                  use value <- decode.field("value", decode.string)
                  decode.success(Concluded(Ok(value)))
                }
                "error" -> {
                  use reason <- decode.field("reason", decode.string)
                  decode.success(Concluded(Error(reason)))
                }
                _ -> decode.failure(Concluded(Ok("")), "result key")
              }
            },
            decode.success,
          )
        }
        _ -> decode.failure(Concluded(Ok("")), "next key")
      }
    },
    decode.success,
  )
}

fn event_decoder(kind) {
  case kind {
    "attached" -> {
      use box_id <- decode.field("box_id", decode.string)
      decode.success(Attached(box_id:))
    }
    "code_submitted" -> {
      use base <- decode.field("base", decode.optional(decode.int))
      use code <- decode.field("code", decode.string)
      decode.success(CodeSubmitted(base:, code:))
    }
    "checkpoint_committed" -> {
      use root <- decode.field("root", decode.optional(decode.string))
      let root =
        option.map(root, fn(root) {
          let assert Ok(#(root, _)) = v1.from_string(root)
          root
        })
      use merged <- decode.field("merged", decode.optional(decode.int))
      use next <- decode.field("next", next_decoder())
      decode.success(CheckpointCommitted(root:, merged:, next:))
    }
    "completed" -> {
      use base <- decode.field("base", decode.optional(decode.int))
      use receipt <- decode.field("receipt", receipt_decoder())
      decode.success(Completed(base:, receipt:))
    }
    "halted" -> decode.success(Halted)
    _ -> decode.failure(Attached(""), "terminal event kind")
  }
}

// Despite being in the data/storage package all views/contraints/queries over a
// specific domain event should be owned by that domain
pub fn response_json(response: response.Response(BitArray)) {
  json.object([
    #("status", json.int(response.status)),
    #("headers", headers_json(response.headers)),
    #("body", json.string(bit_array.base64_encode(response.body, True))),
  ])
}

pub fn response_decoder() {
  use status <- decode.field("status", decode.int)
  use headers <- decode.field("headers", headers_decoder())
  use body <- decode.field("body", body_decoder())
  decode.success(response.Response(status:, headers:, body:))
}

fn headers_json(headers) {
  json.array(headers, fn(header: #(String, String)) {
    json.preprocessed_array([json.string(header.0), json.string(header.1)])
  })
}

fn headers_decoder() {
  decode.list({
    use name <- decode.field(0, decode.string)
    use value <- decode.field(1, decode.string)
    decode.success(#(name, value))
  })
}

fn body_decoder() {
  use encoded <- decode.then(decode.string)
  case bit_array.base64_decode(encoded) {
    Ok(body) -> decode.success(body)
    Error(Nil) -> decode.failure(<<>>, "Base64")
  }
}
