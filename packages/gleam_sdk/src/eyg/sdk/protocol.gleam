//// Check and run EYG from any language, by exchanging JSON-RPC 2.0 messages.
////
//// The client sends requests:
////
//// - `check` with `code` or `path` replies `{type}`.
//// - `run` with `code` or `path` replies `{value}`.
//// - `call` with `function` and `arguments` replies `{value}`, for a function in an
////   earlier value.
//// - `prepare` with `packages` loads the latest releases, later programs need no network.
////
//// A program without a value replies `{failure: {kind, message}}`.
////
//// `run` and `call` have an optional `effects` object saying who answers each effect.
//// `"computer"` performs it here. `"client"` sends the client a `perform` request with
//// `label` and `input`, the reply is `{value}`. An effect not in the object is unavailable.
//// Without `effects` the computer answers them all.
//// Messages use standard out and in, so the client answers `StandardOut` and `StandardIn`
//// even when the computer is asked to.
////
//// The state of a stopped program is a value. So a client can make other requests, for
//// example to call a function, before it replies to `perform`.

import eyg/sdk.{type Failure, type Progress, type Session, type Value}
import eyg/sdk/data
import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/system
import touch_grass/source

pub opaque type Server {
  Server(
    session: Session,
    functions: data.Functions,
    /// Programs waiting for the client to answer an effect.
    waiting: Dict(String, Waiting),
    counter: Int,
  )
}

type Waiting {
  Waiting(request: Json, effects: Effects, resume: fn(Value) -> Progress)
}

type Effects =
  Option(Dict(String, By))

type By {
  Computer
  Client
}

pub fn new(session: Session) -> Server {
  Server(session:, functions: dict.new(), waiting: dict.new(), counter: 0)
}

/// Handle one message, returning the messages to send.
pub fn handle(
  server: Server,
  message: String,
) -> system.Effect(#(Server, List(Json))) {
  case json.parse(message, message_decoder()) {
    Error(_) -> invalid(server, json.null(), -32_700, "not a JSON-RPC message")
    Ok(Response(id, result)) ->
      case dict.get(server.waiting, id) {
        Error(Nil) -> invalid(server, json.null(), -32_600, "unknown id " <> id)
        Ok(waiting) ->
          case
            decode.run(result, {
              use value <- decode.field("value", data.decoder(server.functions))
              decode.success(value)
            })
          {
            // The program keeps waiting so that the client can send another reply.
            Error(_) ->
              invalid(server, json.null(), -32_602, "not a value for " <> id)
            Ok(value) -> {
              let Waiting(request:, effects:, resume:) = waiting
              let waiting = dict.delete(server.waiting, id)
              Server(..server, waiting:)
              |> advance(resume(value), request, effects)
            }
          }
      }
    Ok(Request(id, method, params)) -> request(server, id, method, params)
  }
}

type Message {
  Request(id: Json, method: String, params: Dynamic)
  Response(id: String, result: Dynamic)
}

fn message_decoder() {
  let request = {
    use id <- decode.field(
      "id",
      decode.one_of(decode.map(decode.int, json.int), [
        decode.map(decode.string, json.string),
      ]),
    )
    use method <- decode.field("method", decode.string)
    use params <- decode.optional_field(
      "params",
      dynamic.properties([]),
      decode.dynamic,
    )
    decode.success(Request(id, method, params))
  }
  let response = {
    use id <- decode.field("id", decode.string)
    use result <- decode.field("result", decode.dynamic)
    decode.success(Response(id, result))
  }
  decode.one_of(request, [response])
}

fn request(server: Server, id, method, params) {
  case method {
    "check" -> {
      use input <- parsed(server, id, method, params, input_decoder())
      use program <- load(server, id, input)
      use checked <- system.map(sdk.check(server.session, program))
      case checked {
        Ok(type_) -> #(server, [reply(id, [#("type", json.string(type_))])])
        Error(failure) -> #(server, [failed(id, failure)])
      }
    }
    "run" -> {
      use #(input, check, effects, fuel) <- parsed(server, id, method, params, {
        use input <- decode.then(input_decoder())
        use check <- decode.optional_field("check", True, decode.bool)
        use effects <- effects_field()
        use fuel <- decode.optional_field(
          "fuel",
          server.session.fuel,
          decode.int,
        )
        decode.success(#(input, check, effects, fuel))
      })
      use program <- load(server, id, input)
      let session = sdk.Session(..server.session, fuel:)
      let start = fn() {
        advance(server, sdk.start(session, program), id, effects)
      }
      use <- bool.lazy_guard(!check, start)
      use checked <- system.then(sdk.check(session, program))
      case checked {
        Ok(_) -> start()
        Error(failure) -> system.Done(#(server, [failed(id, failure)]))
      }
    }
    "call" -> {
      use #(function, arguments, effects) <- parsed(
        server,
        id,
        method,
        params,
        {
          let value = data.decoder(server.functions)
          use function <- decode.field("function", value)
          use arguments <- decode.field("arguments", decode.list(value))
          use effects <- effects_field()
          decode.success(#(function, arguments, effects))
        },
      )
      sdk.call(server.session, function, arguments)
      |> advance(server, _, id, effects)
    }
    "prepare" -> {
      use packages <- parsed(
        server,
        id,
        method,
        params,
        decode.at(["packages"], decode.list(decode.string)),
      )
      use prepared <- system.map(sdk.prepare(server.session, packages))
      case prepared {
        Ok(session) -> #(Server(..server, session:), [
          reply(id, [#("packages", json.array(packages, json.string))]),
        ])
        Error(reason) -> #(server, [error(id, -32_000, reason)])
      }
    }
    _ -> invalid(server, id, -32_601, "no method " <> method)
  }
}

fn parsed(server, id, method, params, decoder, then) {
  case decode.run(params, decoder) {
    Ok(params) -> then(params)
    Error(errors) ->
      invalid(server, id, -32_602, method <> ": " <> describe(errors))
  }
}

fn input_decoder() {
  decode.one_of(decode.at(["code"], decode.map(decode.string, source.Code)), [
    decode.at(["path"], decode.map(decode.string, source.File)),
  ])
}

fn effects_field(then) {
  let by =
    decode.then(decode.string, fn(by) {
      case by {
        "computer" -> decode.success(Computer)
        "client" -> decode.success(Client)
        _ -> decode.failure(Computer, "computer or client")
      }
    })
  decode.optional_field(
    "effects",
    None,
    decode.map(decode.dict(decode.string, by), Some),
    then,
  )
}

fn load(server: Server, id, input, then) {
  use program <- system.then(case input {
    source.File(path) -> sdk.load(server.session, path)
    source.Code(code) -> system.Done(sdk.parse(code))
    source.Stdin ->
      system.Done(Error(sdk.Failure(sdk.Syntax, "error: no program")))
  })
  case program {
    Ok(program) -> then(program)
    Error(failure) -> system.Done(#(server, [failed(id, failure)]))
  }
}

/// Run until the program is finished or needs the client.
fn advance(server: Server, progress, id, effects: Effects) {
  let Server(session:, functions:, ..) = server
  use #(stop, session) <- system.map(to_client(progress, session, effects))
  let server = Server(..server, session:)
  case stop {
    Ended(Ok(value)) -> {
      let #(value, functions) = data.encode(value, functions)
      #(Server(..server, functions:), [reply(id, [#("value", value)])])
    }
    Ended(Error(failure)) -> #(server, [failed(id, failure)])
    Asked(label, input, resume) -> {
      let #(input, functions) = data.encode(input, functions)
      let counter = server.counter + 1
      let ask = "perform-" <> int.to_string(counter)
      let waiting =
        dict.insert(server.waiting, ask, Waiting(id, effects, resume))
      let message =
        envelope([
          #("id", json.string(ask)),
          #("method", json.string("perform")),
          #(
            "params",
            json.object([#("label", json.string(label)), #("input", input)]),
          ),
        ])
      #(Server(..server, functions:, counter:, waiting:), [message])
    }
  }
}

type Stop {
  Ended(Result(Value, Failure))
  Asked(label: String, input: Value, resume: fn(Value) -> Progress)
}

fn to_client(
  progress: Progress,
  session: Session,
  effects: Effects,
) -> system.Effect(#(Stop, Session)) {
  let computer = sdk.on_computer(session)
  case progress {
    sdk.Performed(label:, input:, location:, resume:) -> {
      let by = case effects {
        None -> Ok(Computer)
        Some(effects) -> dict.get(effects, label)
      }
      // These streams carry the protocol.
      let by = case label {
        "StandardOut" | "StandardIn" -> result.replace(by, Client)
        _ -> by
      }
      case by {
        Ok(Client) ->
          system.Done(#(
            Asked(label, input, fn(value) { resume(Ok(value)) }),
            session,
          ))
        Ok(Computer) -> {
          use #(reply, Nil) <- system.then(computer(label, input, location, Nil))
          to_client(resume(reply), session, effects)
        }
        Error(Nil) -> {
          use #(reply, Nil) <- system.then(sdk.unhandled(label, input, Nil))
          to_client(resume(reply), session, effects)
        }
      }
    }
    _ -> {
      use #(progress, session) <- system.then(sdk.load_reference(
        progress,
        session,
      ))
      case progress {
        sdk.Finished(result) -> system.Done(#(Ended(result), session))
        _ -> to_client(progress, session, effects)
      }
    }
  }
}

fn reply(id, fields) {
  envelope([#("id", id), #("result", json.object(fields))])
}

fn failed(id, failure: Failure) {
  let sdk.Failure(kind:, message:) = failure
  let kind = case kind {
    sdk.Syntax -> "syntax"
    sdk.Type -> "type"
    sdk.Runtime -> "runtime"
    sdk.OutOfFuel -> "out_of_fuel"
  }
  let failure =
    json.object([
      #("kind", json.string(kind)),
      #("message", json.string(message)),
    ])
  reply(id, [#("failure", failure)])
}

fn invalid(server, id, code, message) {
  system.Done(#(server, [error(id, code, message)]))
}

fn error(id, code, message) {
  let error =
    json.object([#("code", json.int(code)), #("message", json.string(message))])
  envelope([#("id", id), #("error", error)])
}

fn envelope(fields) {
  json.object([#("jsonrpc", json.string("2.0")), ..fields])
}

fn describe(errors: List(decode.DecodeError)) {
  list.map(errors, fn(error) {
    "expected "
    <> error.expected
    <> case error.path {
      [] -> ""
      path -> " at " <> string.join(path, ".")
    }
  })
  |> string.join(", ")
}

/// The number of programs waiting for the client.
pub fn waiting(server: Server) -> Int {
  dict.size(server.waiting)
}
