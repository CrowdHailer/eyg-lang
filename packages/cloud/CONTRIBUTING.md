# Contributing to Cloud.

## Local setup

Create `.env.prod` for connecting to prod services, based on `.env.local`.

```sh
docker compose --env-file .env.local up -d --wait
docker compose --env-file .env.local down --volumes
```

Use `--env-file .env.local` for subsequent Compose commands too. Compose uses
this file for variable substitution; exported shell variables take precedence.
To run Gleam with the same configuration:

```sh
(set -a; source .env.local; set +a; gleam run)
(set -a; source .env.local; set +a; gleam test)
```

### WASI commands

Cloud tests use the same [WASI runner](../wasi_runner/README.md) as the CLI.
From this directory install it with `cargo install --locked --path ../wasi_runner`.
For a development build use `(cd ../wasi_runner && cargo build --locked)` and
`export EYG_WASI_RUN="$PWD/../wasi_runner/target/debug/eyg-wasi-run"`.
The Cloud Dockerfile builds a release binary. No Rust toolchain is needed
in the running container. See the [effect guide](../../guides/wasi_exec.md)
for loading modules, policy checks and testing locally.

### Database

Run a SQL query against the configured database using the dev task:

```sh
(set -a; source .env.local; set +a; gleam dev db query "SELECT 42")
```

Run the migrations using application dev scripts

```sh
# Make sure the `priv` and `priv/migrations` directories exist
(set -a; source .env.local; set +a; gleam run -m cigogne new --name NAME)
(set -a; source .env.local; set +a; gleam dev migrate)
(set -a; source .env.local; set +a; gleam dev migrate 1)
(set -a; source .env.local; set +a; gleam dev rollback 1)
```

### S3 storage

S3 from railway.com is the backend for the content addressible storage (CAS).
Fetch credentials from the project bucket, credentials tab. 


Check blob storage using the dev tasks.

```sh
source .env.prod && gleam dev blobs ..
```
