import cloud/app/config
import gleam/option.{Some}
import pog

pub fn start(postgres_pool_name, postgres) {
  build_config(postgres_pool_name, postgres)
  |> pog.start()
}

pub fn supervised(postgres_pool_name, postgres) {
  build_config(postgres_pool_name, postgres)
  |> pog.supervised()
}

pub fn build_config(postgres_pool_name, postgres) {
  let config.Postgres(host:, port:, password:) = postgres
  pog.default_config(postgres_pool_name)
  |> pog.host(host)
  |> pog.port(port)
  |> pog.password(Some(password))
  |> pog.pool_size(2)
}
