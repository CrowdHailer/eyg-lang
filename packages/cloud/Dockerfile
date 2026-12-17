# Build the cloud service from the repository root so path dependencies are available.
#   docker build -f packages/cloud/Dockerfile .
FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine AS build
# jargon, the Argon2 password hashing under argus, compiles C.
# git fetches gleam_httpc, see notes/streaming-with-httpc.md.
RUN apk add --no-cache build-base git
COPY packages /app/packages
WORKDIR /app/packages/cloud
# Hex limits requests from shared build machines, so downloading dependencies is tried again after a minute.
RUN for i in 1 2 3 4 5; do gleam deps download && break; sleep 60; done
RUN gleam export erlang-shipment

FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine
COPY --from=build /app/packages/cloud/build/erlang-shipment /app
# Read from the working directory when the service starts.
COPY packages/cloud/policy.eyg packages/cloud/right_on.eyg packages/cloud/right_on_slack.eyg /app/
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["run"]
