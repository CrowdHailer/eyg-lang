# Contributing to Cloud

## Local setup

Run the following in Bash from `packages/cloud`. CI uses Gleam 1.19.2,
Erlang/OTP 28 and rebar3. Install a C toolchain for Argon2 and Docker Compose. Compose provides
PostgreSQL on 5433 and SeaweedFS on 8333. Gleam, the egress proxy and Chromium
run on the host.

```sh
source .env.local
docker compose --env-file .env.local up -d --wait
gleam deps download
gleam dev migrate
```

Use the checked-in local settings for development. Shell variables override
Compose substitutions. Keep production credentials in a separate, ignored
`.env.prod` file. Never run the test suite against production.

### Browser and tests

Install Go 1.22+ and sandbox-capable Chromium. Debian packages are
`chromium` and `chromium-sandbox`. Use an ordinary user. On macOS set
`EYG_CHROMIUM` to the Chrome executable inside the application bundle.
From `packages/cloud`, build the [WASI runner](#wasi-commands), network
proxy and local test gateway.

```sh
export EYG_CHROMIUM="$(command -v chromium)"
test -x "$EYG_CHROMIUM"
(cd ../wasi_runner && cargo build --locked)
export EYG_WASI_RUN="$PWD/../wasi_runner/target/debug/eyg-wasi-run"
mkdir -p build/bin
(cd ../egress && CGO_ENABLED=0 go build -o ../cloud/build/bin/eyg-egress .)
(cd ../egress && go build -o ../cloud/build/bin/eyg-fixture ./integration)
export EYG_EGRESS="$PWD/build/bin/eyg-egress"
gleam build --target erlang --warnings-as-errors
build/bin/eyg-fixture gleam test --target erlang
gleam run
```

To exercise Screen and WASI windows on Linux, install `xvfb` and run these
additional steps from the same shell after stopping `gleam run`. The helper
creates isolated displays. Leave all three permissions unset to continue
using headless Chromium.

```sh
(cd ../screen && go test ./... && CGO_ENABLED=0 go build -o ../cloud/build/bin/eyg-screen .)
export EYG_SCREEN="$PWD/build/bin/eyg-screen"
export EYG_WINDOW=1 EYG_SCREEN_CAPTURE=1 EYG_SCREEN_INPUT=1
build/bin/eyg-fixture gleam test --target erlang
gleam run
```

The API listens on port 8080 by default. Use `PORT=3000 gleam run` to
change it. The wrapper runs tests with a local upstream browser proxy,
checks that private resources were blocked and exits. The tests cover
the EYG session, file transfers, terminal cancellation and a PNG stored
in the box. With all three grants the terminal also runs a
[WASI panel alongside Chromium](../../dark/screen/alongside.eyg) and tests
focus changes, typing and screen captures. The test installs the guest in
the box for you. For unrelated work leave `EYG_CHROMIUM` unset and run
`gleam test` directly. Set `EYG_BROWSER_ROOT` to the repository root if
launching outside `packages/cloud`.

See the [Browser guide](./browser.md) for deployment and the
[CLI setup](../../dark/browser/README.md) for the independent local runner.

Stop the services with `docker compose --env-file .env.local down`.
Adding `--volumes` deletes the local database and all local bucket contents.

### WASI commands

Cloud tests use the same [WASI runner](../wasi_runner/README.md) as the CLI.
From this directory install it with `cargo install --locked --path ../wasi_runner`.
The development build above uses `EYG_WASI_RUN` to select the local binary.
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
