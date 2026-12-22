# Gleam

Implement bindings to the gleam build tool in `dark/gleam/index.eyg`, using the `Exec` effect of the CLI.
Cover the gleam subcommands a build script needs and give targets and runtimes as tagged values.
Pass gleam only the environment it needs.
Separate gleam failing (a non zero exit) from gleam not being run.
Add deterministic tests with aok's `expect.exec` and check the bindings against the real gleam.
