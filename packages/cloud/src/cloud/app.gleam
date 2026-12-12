//// The service: its database, the workers of terminals and chats, the server and the schedules of boxes, each supervised.

import cloud/apex/context
import cloud/apex/server
import cloud/app/config
import cloud/compute/schedule
import cloud/storage/db/pool
import gleam/erlang/process
import gleam/otp/static_supervisor as supervisor
import pog
import reki

pub fn start(config: config.Config) {
  let pool_name = process.new_name("db_pool")
  let conn = pog.named_connection(pool_name)
  let terminals = reki.new()
  let chats = reki.new()
  // The storage of an organisation, for the schedules of its boxes.
  let service = context.from_config(config, conn, terminals, chats)
  supervisor.new(supervisor.OneForOne)
  |> supervisor.add(pool.supervised(pool_name, config.postgres))
  |> supervisor.add(reki.supervised(terminals))
  |> supervisor.add(reki.supervised(chats))
  |> supervisor.add(server.supervised(config, conn, terminals, chats))
  |> supervisor.add(schedule.supervised(
    conn,
    context.storage(service, _),
    config.hub,
    terminals,
  ))
  |> supervisor.start
}
