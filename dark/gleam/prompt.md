# Gleam

Implement bindings to the gleam build tool in `dark/gleam/index.eyg`, using the `Exec` effect of the CLI.
Mirror the Gleam CLI in the current working directory, e.g. `gleam.version({})`, without requiring configuration.
Use the project's default target and runtime unless explicitly selected with tagged values.
Use the host environment by default and allow overrides.
Separate gleam failing (a non zero exit) from gleam not being run.
Add deterministic tests with aok's `expect.exec` and check the bindings against the real gleam.
