//// Serve the protocol of `eyg/sdk/protocol` on stdin and stdout, one message on each line.

import eyg/sdk
import eyg/sdk/protocol
import eyg/sdk/runtime
import gleam/javascript/promise.{type Promise}
import gleam/json
import gleam/list
import loam/execute
import loam/system

/// Serve until the input ends.
pub fn execute(
  context: runtime.Context,
  state: execute.State,
) -> Promise(Result(Int, String)) {
  sdk.Session(context:, references: state, fuel: sdk.default_fuel)
  |> protocol.new
  |> serve(lines())
}

fn serve(server, lines) -> Promise(Result(Int, String)) {
  use line <- promise.await(next_line(lines))
  case line {
    Error(Nil) -> promise.resolve(Ok(0))
    Ok("") -> serve(server, lines)
    Ok(line) -> {
      use server <- promise.await(
        system.run({
          use #(server, replies) <- system.then(protocol.handle(server, line))
          use Nil <- system.map(
            system.each(
              list.map(replies, fn(reply) {
                system.stdout(json.to_string(reply))
              }),
            ),
          )
          server
        }),
      )
      serve(server, lines)
    }
  }
}

type Lines

@external(javascript, "./rpc_ffi.mjs", "lines")
fn lines() -> Lines

@external(javascript, "./rpc_ffi.mjs", "nextLine")
fn next_line(lines: Lines) -> Promise(Result(String, Nil))
