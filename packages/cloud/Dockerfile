# Build the cloud service from the repository root so path dependencies are available.
#   docker build -f packages/cloud/Dockerfile .
FROM erlang:28-slim AS build
COPY --from=ghcr.io/gleam-lang/gleam:v1.19.2-erlang-slim /bin/gleam /usr/local/bin/gleam
# jargon, the Argon2 password hashing under argus, compiles C.
RUN apt-get update && apt-get install -y --no-install-recommends build-essential ca-certificates
COPY packages /app/packages
WORKDIR /app/packages/cloud
# Hex limits requests from shared build machines, so downloading dependencies is tried again after a minute.
RUN for i in 1 2 3 4; do gleam deps download && exit 0; sleep 60; done; gleam deps download
# Read policy and trigger programs from the working directory at startup.
RUN gleam export erlang-shipment \
    && cp policy.eyg right_on.eyg right_on_slack.eyg build/erlang-shipment/ \
    && chmod -R a+rX build/erlang-shipment

FROM rust:1.100.1-slim-trixie AS wasi
WORKDIR /src
COPY packages/wasi_runner/Cargo.toml packages/wasi_runner/Cargo.lock ./
COPY packages/wasi_runner/src src
RUN cargo build --release --locked

FROM erlang:28-slim
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home cloud
ENV HOME=/home/cloud
COPY --from=wasi /src/target/release/eyg-wasi-run /usr/local/bin/
COPY --from=build /app/packages/cloud/build/erlang-shipment /app
USER cloud
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["run"]
