import cloud/apex/context
import cloud/app
import cloud/config
import cloud/old
import gleam/erlang/process
import gleam/io

pub fn main() -> Nil {
  start("production")
}

pub fn start(mode) {
  io.println("Starting in " <> mode <> " mode.")
  let assert Ok(config) = config.from_env()
  let service = app.start(config)
  old.start(service.conn, context.assistance(service, _), config.bucket)
  process.sleep_forever()
}
