//// The service: its database, the terminals, the completions arriving in chats and the server, each supervised.

import cloud/apex/context
import cloud/apex/server
import cloud/assistance/live
import cloud/compute/terminal
import cloud/config
import cloud/storage/db/pool
import gleam/erlang/process
import gleam/otp/static_supervisor as supervisor
import pog

pub fn start(config: config.Config) {
  let pool_name = process.new_name("db_pool")
  let conn = pog.named_connection(pool_name)
  let terminals = terminal.new(config.hub)
  let live = live.new()
  let service = context.from_config(config, conn, terminals, live)
  supervisor.new(supervisor.OneForOne)
  |> supervisor.add(pool.supervised(pool_name, config.postgres))
  |> supervisor.add(terminal.supervised(terminals))
  |> supervisor.add(live.supervised(live))
  |> supervisor.add(server.supervised(config, service))
  |> supervisor.start
}
