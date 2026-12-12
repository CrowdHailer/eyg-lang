import gleam/dynamic/decode
import gleam/http/request
import gleam/json
import multiformats/cid/v1
import pog

pub fn for_box(organisation: String, box_id: String) -> pog.Query(String) {
  "SELECT entity_id FROM organisation_events
WHERE organisation = $1 AND entity_type = 'terminal' AND kind = 'attached'
AND payload ->> 'box' = $2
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

pub type Event {
  Attached(box_id: String)
  // TODO rename as source
  CodeSubmitted(base: Int, code: String)
  CheckpointCommitted(root: v1.Cid, merged: Int, next: Next)
}

pub type Next {
  Fetch(request.Request(BitArray))
  Concluded(Result(String, String))
}

/// Fetch does not commit the request as it might have sensitive information.
/// Restarting always resumes with a network error response
pub fn next_to_json(next: Next) {
  let #(key, rest) = case next {
    Fetch(_request) -> #("fetch", [])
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
        "fetch" ->
          decode.success(Fetch(request.new() |> request.set_body(<<>>)))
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
    _ -> decode.failure(Attached(""), "terminal event kind")
  }
}
// Despite being in the data/storage package all views/contraints/queries over a
// specific domain event should be owned by that domain
