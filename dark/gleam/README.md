# Gleam

Run [Gleam](https://gleam.run) from the EYG shell or a build script. Commands use the shell's current working directory, `PATH` and environment.

In the shell, from `packages/gleam_cli`:

```eyg
let gleam = import "../../dark/gleam/index.eyg"
gleam.version({})
```

`version({})` returns the version number as a string, e.g. `Ok("1.19.2")`. Other commands return `Ok(output)` on success, with standard output followed by standard error.
Failures are `Error(Failed({exit, output}))` for a nonzero exit or `Error(NotStarted(reason))` if the command couldn't start. Use `gleam.describe_error(reason)` for a readable message.

## Commands

Use `{}` for commands with no arguments. `build`, `test`, `run` and `dev` use Gleam's project defaults.

| Gleam CLI | EYG |
| --- | --- |
| `gleam --help` | `gleam.help({})` |
| `gleam new app` | `gleam.new("app")` |
| `gleam add lustre` | `gleam.add(["lustre"])` |
| `gleam add --dev gleeunit` | `gleam.add_dev(["gleeunit"])` |
| `gleam remove lustre` | `gleam.remove(["lustre"])` |
| `gleam check` | `gleam.check({})` |
| `gleam build` | `gleam.build({})` |
| `gleam build --target erlang` | `gleam.build_for(Erlang({}))` |
| `gleam test` | `gleam.test({})` |
| `gleam test --target javascript --runtime bun` | `gleam.test_for(Bun({}))` |
| `gleam run` | `gleam.run({})` |
| `gleam run -- --help` | `gleam.run_with(["--help"])` |
| `gleam run --target javascript -- --help` | `gleam.run_for(JavaScript({}), ["--help"])` |
| `gleam dev` | `gleam.dev({})` |
| `gleam format` | `gleam.format({})` |
| `gleam format src test` | `gleam.format_files(["src", "test"])` |
| `gleam format --check src` | `gleam.format_check(["src"])` |
| `gleam deps list` | `gleam.deps.list({})` |
| `gleam docs build` | `gleam.docs.build({})` |
| `gleam export erlang-shipment` | `gleam.export.erlang_shipment({})` |
| `gleam export package-interface` | `gleam.export.package_interface({})` |
| `gleam export package-interface --out api.json` | `gleam.export.package_interface_to("api.json")` |

Also available: `clean({})`, `update({})`, `fix({})`, `deps.download({})`, `deps.outdated({})`, `deps.tree({})` and `deps.update({})`.
Use `Erlang({})`, `JavaScript({})`, `Node({})`, `Deno({})` or `Bun({})` with the `_for` commands. Only `test_for` and `run_for` pass `--runtime`.
For other flags, pass the exact arguments to `gleam.command(["build", "--warnings-as-errors"])`.

## Other projects

`in_directory` returns the same commands for another directory. Relative paths start at the shell's working directory. For example, from the repository root:

```eyg
let gleam = import "./dark/gleam/index.eyg"
let project = gleam.in_directory("packages/loam")
project.test({})
```

Use `configure` to override `program`, `directory` or `environment`:

```eyg
let project = gleam.configure({program: "/opt/bin/gleam", environment: [{key: "MODE", value: "test"}], ..gleam.defaults})
project.build({})
```

The tests expect each command with aok and run no programs:

```sh
eyg script dark/gleam/test.eyg
```
