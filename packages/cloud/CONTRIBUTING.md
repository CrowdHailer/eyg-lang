# Contributing to Cloud.

## Local setup

Create `.env.prod` for connecting to prod services, based on `.env.local`.

```sh
docker compose --env-file .env.local up -d --wait
```

Use `--env-file .env.local` for subsequent Compose commands too. Compose uses
this file for variable substitution; exported shell variables take precedence.
To run Gleam with the same configuration:

```sh
(set -a; source .env.local; set +a; gleam run)
(set -a; source .env.local; set +a; gleam test)
```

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

### Tests

Tests read and write blocks in the local S3.

```sh
(set -a; source .env.local; set +a; gleam test)
```

### Terminal interface

The terminal interface is the `cloud_client` package, compiled to JavaScript and served from `priv/client`.
Build it after changing it:

```sh
(cd ../cloud_client && gleam build) && rm -rf priv/client && cp -r ../cloud_client/build/dev/javascript priv/client
```

Chats need an llm, `OLLAMA_ORIGIN` and `OLLAMA_MODEL` point the service at an Ollama, such as one running locally.

### S3 storage

S3 from railway.com is the backend for the content addressible storage (CAS).
Fetch credentials from the project bucket, credentials tab. 


Check blob storage using the dev tasks.

```sh
source .env.prod && gleam dev blobs ..
```
