# Gleam

Bindings to the [gleam](https://gleam.run) build tool, for build scripts run with the EYG CLI.
Each function runs `gleam` on the host with the `Exec` effect, so they only work on the CLI.

```eyg
let gleam = import "./dark/gleam/index.eyg"
let project = gleam.from_env("packages/my_app")
match gleam.test(project, Erlang({})) {
  Ok(output) -> { 0 }
  Error(reason) -> {
    let _ = perform StandardError(gleam.describe_error(reason))
    1
  }
}
```

`from_env(directory)` passes the CLI's `PATH` and `HOME` (and `XDG_CACHE_HOME`, `XDG_CONFIG_HOME` when set) to gleam and nothing else.
A relative directory is relative to the CLI's working directory, `in_directory` moves to a directory relative to the current one.
Use `config(directory, environment)` to give the environment yourself and `with_program(config, path)` to run a particular gleam executable.

Every operation returns `Ok(output)` when gleam exits with 0.
Otherwise the error is `Failed({exit, output})`, i.e. a failing test or a compile error, or `NotStarted(reason)` when gleam cannot be run.
`output` holds standard output and standard error together.

Operations: `version`, `new`, `add`, `add_dev`, `remove`, `build`, `check`, `test`, `run`, `format`, `format_check`, `clean`,
`download_dependencies`, `list_dependencies`, `update`, `fix`, `build_documentation`, `export_erlang_shipment` and `export_package_interface`.
`command(config, arguments)` runs any other command.
Targets are `Erlang({})`, `JavaScript({})` and the JavaScript runtimes `Node({})`, `Deno({})` and `Bun({})`.

The tests expect each command with aok and run no programs:

```sh
eyg script dark/gleam/test.eyg
```
