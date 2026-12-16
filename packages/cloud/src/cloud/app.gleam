import cloud/apex/server
import cloud/app/config
import cloud/storage/db/pool
import gleam/erlang/process
import gleam/otp/static_supervisor as supervisor
import pog
import reki

pub fn start(config: config.Config) {
  let pool_name = process.new_name("db_pool")
  let conn = pog.named_connection(pool_name)
  let terminals = reki.new()
  supervisor.new(supervisor.OneForOne)
  |> supervisor.add(pool.supervised(pool_name, config.postgres))
  |> supervisor.add(reki.supervised(terminals))
  |> supervisor.add(server.supervised(config, conn, terminals))
  |> supervisor.start
}
