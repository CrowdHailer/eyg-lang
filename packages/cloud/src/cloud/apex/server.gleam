import cloud/apex/router
import cloud/config
import howdy
import howdy/health
import howdy/logger

pub fn start(config, context) {
  build(config, context)
  |> howdy.start
}

pub fn supervised(config, context) {
  build(config, context)
  |> howdy.supervised
}

fn build(config: config.Config, context) {
  howdy.new()
  |> howdy.bind(to: "0.0.0.0")
  |> howdy.listening(on: config.port)
  |> howdy.health_check(health.new() |> health.at(path: "/health"))
  |> howdy.middleware(logger.log)
  |> howdy.controller(router.route(context))
}
/// The server module is where we start a process and move from functional core to describing OTP trees
