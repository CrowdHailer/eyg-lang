# The cloud service and its terminal interface. Build from the root of the repository, the packages depend on others by path.
#   docker build -f packages/cloud/Dockerfile .
FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine AS build
# jargon, the Argon2 password hashing under argus, compiles C.
RUN apk add --no-cache build-base
COPY packages /app/packages
# Hex limits requests from shared build machines, so downloading dependencies is tried again after a minute.
WORKDIR /app/packages/cloud_client
RUN for i in 1 2 3 4 5; do gleam deps download && break; sleep 60; done
RUN gleam build && rm -rf ../cloud/priv/client && cp -r build/dev/javascript ../cloud/priv/client
WORKDIR /app/packages/cloud
RUN for i in 1 2 3 4 5; do gleam deps download && break; sleep 60; done
RUN gleam export erlang-shipment

FROM ghcr.io/gleam-lang/gleam:v1.19.2-erlang-alpine
COPY --from=build /app/packages/cloud/build/erlang-shipment /app
# Read from the working directory when the service starts.
COPY packages/cloud/policy.eyg packages/cloud/right_on.eyg packages/cloud/right_on_slack.eyg /app/
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["run"]
