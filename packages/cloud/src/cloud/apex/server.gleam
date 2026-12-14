import cloud/apex/context
import cloud/apex/router
import howdy
import howdy/health
import howdy/logger

pub fn start(config, conn, terminals) {
  build(config, conn, terminals)
  |> howdy.start
}

pub fn supervised(config, conn, terminals) {
  build(config, conn, terminals)
  |> howdy.supervised
}

fn build(config, conn, terminals) {
  let context = context.from_config(config, conn, terminals)

  howdy.new()
  |> howdy.bind(to: "0.0.0.0")
  |> howdy.listening(on: config.port)
  |> howdy.health_check(health.new() |> health.at(path: "/health"))
  |> howdy.middleware(logger.log)
  |> howdy.controller(router.route(context))
}
/// The server module is where we start a process and move from functional core to describing OTP trees
