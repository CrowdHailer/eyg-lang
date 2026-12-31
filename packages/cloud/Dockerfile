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

FROM golang:1.26-alpine AS native
ENV CGO_ENABLED=0
WORKDIR /src/egress
COPY packages/egress/go.mod packages/egress/main.go ./
RUN go build -trimpath -o /eyg-egress .
WORKDIR /src/screen
COPY packages/screen/go.mod packages/screen/go.sum packages/screen/*.go ./
RUN go build -trimpath -o /eyg-screen .

FROM scratch AS browser
COPY --from=native /eyg-egress /eyg-screen /
# Preserve relative imports in the EYG modules shared with the CLI.
COPY dark/browser/session.eyg dark/browser/actions.eyg dark/browser/tree.eyg \
    dark/browser/evaluation.eyg /dark/browser/
COPY dark/chromium/index.eyg /dark/chromium/
COPY eyg_packages/json/index.eyg eyg_packages/json/encode.eyg /eyg_packages/json/

FROM erlang:28-slim
WORKDIR /app
# Keep the Chromium sandbox enabled.
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates chromium chromium-sandbox fonts-liberation tini xvfb \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 1777 /tmp/.X11-unix \
    && useradd --create-home cloud
ENV HOME=/home/cloud EYG_CHROMIUM=/usr/bin/chromium EYG_BROWSER_ROOT=/app/browser \
    EYG_EGRESS=/app/browser/eyg-egress EYG_SCREEN=/app/browser/eyg-screen
COPY --from=wasi /src/target/release/eyg-wasi-run /usr/local/bin/
COPY --from=build /app/packages/cloud/build/erlang-shipment /app
COPY --from=browser --chmod=u=rwX,go=rX / /app/browser/
# Screen input can reach native UI. Keep file pickers and local URLs disabled.
COPY --chmod=644 packages/cloud/chromium-policy.json /etc/chromium/policies/managed/eyg.json
USER cloud
# Reap orphaned helpers when a session is cancelled.
ENTRYPOINT ["/usr/bin/tini", "--", "/app/entrypoint.sh"]
CMD ["run"]
