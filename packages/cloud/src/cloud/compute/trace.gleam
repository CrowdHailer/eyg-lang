//// OpenTelemetry spans for a terminal, made from its events.
////
//// The terminal is one span, each piece of code sent to it is a span in it and each request is a span in that.
//// A request span starts when the request is recorded and ends when its response is recorded.
//// Spans are encoded as OTLP JSON, which can be posted to any OpenTelemetry collector.

import cloud/storage/data/terminals.{type Event}
import gleam/bit_array
import gleam/crypto
import gleam/http
import gleam/http/request
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/uri

pub type Span {
  Span(
    id: String,
    parent: Option(String),
    name: String,
    // A span for a request to another service.
    client: Bool,
    start: Int,
    end: Int,
    attributes: List(#(String, String)),
    error: Option(String),
  )
}

/// `timeline` is every event of the terminal with the time it was recorded, in microseconds.
pub fn spans(terminal: String, timeline: List(#(Int, Event))) -> List(Span) {
  // Spans are numbered by their first event.
  let log = list.index_map(timeline, fn(event, i) { #(i, event.0, event.1) })
  case log, list.last(log) {
    [#(_, start, _), ..], Ok(#(_, end, _)) -> {
      let id = span_id(terminal, -1)
      let attributes = [#("terminal.id", terminal)]
      let root = Span(id, None, "terminal", False, start, end, attributes, None)
      [root, ..runs(terminal, id, log)]
    }
    _, _ -> []
  }
}

// Each piece of code runs until it finishes, is rejected or is halted.
fn runs(terminal, parent, log) {
  case log {
    [] -> []
    [#(i, start, terminals.CodeSubmitted(code:, ..)), ..log] -> {
      let #(events, log) =
        list.split_while(log, fn(event) {
          case event.2 {
            terminals.CodeSubmitted(..) -> False
            _ -> True
          }
        })
      let #(end, error) =
        list.find_map(events, fn(event) {
          case event {
            #(
              _,
              at,
              terminals.CheckpointCommitted(
                next: terminals.Concluded(Ok(_)),
                ..,
              ),
            ) -> Ok(#(at, None))
            #(
              _,
              at,
              terminals.CheckpointCommitted(
                next: terminals.Concluded(Error(reason)),
                ..,
              ),
            )
            | #(_, at, terminals.CheckpointRejected(reason:, ..)) ->
              Ok(#(at, Some(reason)))
            #(_, at, terminals.Halted) -> Ok(#(at, Some("halted")))
            _ -> Error(Nil)
          }
        })
        |> result_or(fn() {
          case list.last(events) {
            Ok(#(_, at, _)) -> #(at, Some("unfinished"))
            Error(Nil) -> #(start, Some("unfinished"))
          }
        })
      let id = span_id(terminal, i)
      let attributes = [#("eyg.code", code)]
      [
        Span(id, Some(parent), "run", False, start, end, attributes, error),
        ..list.append(
          requests(terminal, id, events),
          runs(terminal, parent, log),
        )
      ]
    }
    [_, ..log] -> runs(terminal, parent, log)
  }
}

fn result_or(result, otherwise) {
  case result {
    Ok(value) -> value
    Error(Nil) -> otherwise()
  }
}

fn requests(terminal, parent, events) {
  case events {
    [] -> []
    [
      #(
        i,
        start,
        terminals.CheckpointCommitted(next: terminals.Fetch(request), ..),
      ),
      ..events
    ] -> {
      let #(end, response, events) = case events {
        [#(_, end, terminals.Resumed(response:, ..)), ..events] -> #(
          end,
          response,
          events,
        )
        _ -> #(start, Error("no response was recorded"), events)
      }
      let method = http.method_to_string(request.method) |> string.uppercase
      let attributes = [
        #("http.request.method", method),
        #("url.full", uri.to_string(request.to_uri(request))),
      ]
      let #(attributes, error) = case response {
        Ok(response) -> #(
          [
            #("http.response.status_code", int.to_string(response.status)),
            ..attributes
          ],
          None,
        )
        Error(reason) -> #(attributes, Some(reason))
      }
      let id = span_id(terminal, i)
      [
        Span(id, Some(parent), method, True, start, end, attributes, error),
        ..requests(terminal, parent, events)
      ]
    }
    [_, ..events] -> requests(terminal, parent, events)
  }
}

/// The id of a span, from what it is part of and the entry it starts at.
pub fn span_id(of: String, i: Int) -> String {
  hex(<<of:utf8, i:64>>, 8)
}

fn hex(seed, bytes) {
  let assert Ok(id) =
    crypto.hash(crypto.Sha256, seed) |> bit_array.slice(0, bytes)
  string.lowercase(bit_array.base16_encode(id))
}

/// An OTLP export request with every span of the terminal.
pub fn encode(terminal: String, spans: List(Span)) -> json.Json {
  otlp(terminal, "cloud/terminals", spans)
}

/// An OTLP export request with the spans, the trace's id is made from `of`.
pub fn otlp(of: String, scope: String, spans: List(Span)) -> json.Json {
  let trace = hex(<<of:utf8>>, 16)
  json.object([
    #(
      "resourceSpans",
      json.preprocessed_array([
        json.object([
          #(
            "resource",
            json.object([
              #("attributes", attributes([#("service.name", "eyg-cloud")])),
            ]),
          ),
          #(
            "scopeSpans",
            json.preprocessed_array([
              json.object([
                #("scope", json.object([#("name", json.string(scope))])),
                #("spans", json.array(spans, encode_span(trace, _))),
              ]),
            ]),
          ),
        ]),
      ]),
    ),
  ])
}

fn encode_span(trace, span: Span) {
  let kind = case span.client {
    True -> 3
    False -> 1
  }
  let status = case span.error {
    None -> [#("code", json.int(1))]
    Some(reason) -> [#("code", json.int(2)), #("message", json.string(reason))]
  }
  let parent = case span.parent {
    Some(parent) -> [#("parentSpanId", json.string(parent))]
    None -> []
  }
  json.object(
    [
      #("traceId", json.string(trace)),
      #("spanId", json.string(span.id)),
      ..parent
    ]
    |> list.append([
      #("name", json.string(span.name)),
      #("kind", json.int(kind)),
      #("startTimeUnixNano", json.string(int.to_string(span.start * 1000))),
      #("endTimeUnixNano", json.string(int.to_string(span.end * 1000))),
      #("attributes", attributes(span.attributes)),
      #("status", json.object(status)),
    ]),
  )
}

fn attributes(attributes) {
  json.array(attributes, fn(attribute: #(String, String)) {
    json.object([
      #("key", json.string(attribute.0)),
      #("value", json.object([#("stringValue", json.string(attribute.1))])),
    ])
  })
}
