import gleam/bit_array
import gleam/dynamic/decode
import gleam/http
import gleam/http/request.{type Request, Request}
import gleam/http/response.{type Response, Response}
import gleam/json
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
  events("seq", organisation, terminal_id)
}

/// The events of a terminal, oldest first, each with when it was recorded in microseconds since the Unix epoch.
pub fn timeline(
  organisation: String,
  terminal_id: String,
) -> pog.Query(#(Int, Event)) {
  events(recorded_at, organisation, terminal_id)
}

/// When an event was recorded, in microseconds since the Unix epoch.
pub const recorded_at = "(EXTRACT(EPOCH FROM recorded_at) * 1000000)::BIGINT"

// The first column is the sequence of each event or when it was recorded.
fn events(column, organisation, terminal_id) {
  let sql =
    "SELECT " <> column <> ", kind, payload::TEXT FROM organisation_events
WHERE organisation = $1 AND entity_type = 'terminal' AND entity_id = $2
ORDER BY seq"
  sql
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

pub type Event {
  Attached(box_id: String)
  // TODO rename as source
  CodeSubmitted(base: Int, code: String)
  CheckpointCommitted(root: v1.Cid, merged: Int, next: Next)
  /// The files the code left at `root` conflict with the box at revision `head`, or are not valid.
  /// The code does not continue.
  CheckpointRejected(root: v1.Cid, head: Int, reason: String, next: Next)
  /// The response to the request the code made, or why there is none.
  /// The code continues against the files of the box at revision `base`.
  Resumed(base: Int, response: Result(Response(BitArray), String))
  /// The code stopped before it finished, such as while it waited for a response.
  Halted
  /// The variables of earlier code are cleared, code sent after this starts without them.
  Cleared
}

pub type Next {
  Fetch(Request(BitArray))
  Concluded(Result(String, String))
}

pub fn next_to_json(next: Next) {
  let #(key, rest) = case next {
    Fetch(request) -> #("fetch", [#("request", request_json(request))])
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
        "fetch" -> {
          use request <- decode.field("request", request_decoder())
          decode.success(Fetch(request))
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
      use base <- decode.field("base", decode.int)
      use code <- decode.field("code", decode.string)
      decode.success(CodeSubmitted(base:, code:))
    }
    "checkpoint_committed" -> {
      use root <- decode.field("root", decode.string)
      let assert Ok(#(root, _)) = v1.from_string(root)
      use merged <- decode.field("merged", decode.int)
      use next <- decode.field("next", next_decoder())
      decode.success(CheckpointCommitted(root:, merged:, next:))
    }
    "checkpoint_rejected" -> {
      use root <- decode.field("root", decode.string)
      let assert Ok(#(root, _)) = v1.from_string(root)
      use head <- decode.field("head", decode.int)
      use reason <- decode.field("reason", decode.string)
      use next <- decode.field("next", next_decoder())
      decode.success(CheckpointRejected(root:, head:, reason:, next:))
    }
    "resumed" -> {
      use base <- decode.field("base", decode.int)
      use response <- decode.then(
        decode.one_of(
          decode.at(["response"], decode.map(response_decoder(), Ok)),
          [decode.at(["error"], decode.map(decode.string, Error))],
        ),
      )
      decode.success(Resumed(base:, response:))
    }
    "halted" -> decode.success(Halted)
    "cleared" -> decode.success(Cleared)
    _ -> decode.failure(Attached(""), "terminal event kind")
  }
}

fn request_json(request: Request(BitArray)) {
  json.object([
    #("method", json.string(http.method_to_string(request.method))),
    #("scheme", json.string(http.scheme_to_string(request.scheme))),
    #("host", json.string(request.host)),
    #("port", json.nullable(request.port, json.int)),
    #("path", json.string(request.path)),
    #("query", json.nullable(request.query, json.string)),
    #("headers", headers_json(request.headers)),
    #("body", json.string(bit_array.base64_encode(request.body, True))),
  ])
}

fn request_decoder() {
  use method <- decode.field("method", {
    use method <- decode.then(decode.string)
    case http.parse_method(method) {
      Ok(method) -> decode.success(method)
      Error(Nil) -> decode.failure(http.Get, "Method")
    }
  })
  use scheme <- decode.field("scheme", {
    use scheme <- decode.then(decode.string)
    case http.scheme_from_string(scheme) {
      Ok(scheme) -> decode.success(scheme)
      Error(Nil) -> decode.failure(http.Https, "Scheme")
    }
  })
  use host <- decode.field("host", decode.string)
  use port <- decode.field("port", decode.optional(decode.int))
  use path <- decode.field("path", decode.string)
  use query <- decode.field("query", decode.optional(decode.string))
  use headers <- decode.field("headers", headers_decoder())
  use body <- decode.field("body", body_decoder())
  decode.success(Request(
    method:,
    headers:,
    body:,
    scheme:,
    host:,
    port:,
    path:,
    query:,
  ))
}

pub fn response_json(response: Response(BitArray)) {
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
  decode.success(Response(status:, headers:, body:))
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
// Despite being in the data/storage package all views/contraints/queries over a
// specific domain event should be owned by that domain
