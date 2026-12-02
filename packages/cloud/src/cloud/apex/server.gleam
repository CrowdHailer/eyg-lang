//// One app serves every request, see `router` for the routes.

import cloud/apex/router
import cloud/service.{type System}
import howdy
import howdy/health
import howdy/logger

/// The server accepts connections from anywhere.
/// `/health` says the service is running, for the host's health checks.
pub fn supervised(system: System, port: Int) {
  app(system)
  |> howdy.bind(to: "0.0.0.0")
  |> howdy.listening(on: port)
  |> howdy.supervised
}

pub fn app(system: System) -> howdy.App {
  howdy.new()
  |> howdy.health_check(health.new() |> health.at(path: "/health"))
  |> howdy.middleware(logger.log)
  |> howdy.controller(router.controller(system))
}
