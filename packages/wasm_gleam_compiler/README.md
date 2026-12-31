# Gleam CLI for WASI

Build the Gleam v1.19.2 CLI as a WASI command.
[`wasi.patch`](wasi.patch) replaces the parts of the CLI that WASI Preview 1 does not have.

Install Rust through rustup and Clang with WebAssembly support, then build the module.

```sh
./build.sh
```

## Build a project

[`gleam.eyg`](examples/gleam.eyg) uses `WasiExec` to run the CLI on the project in the current directory.

```sh
eyg script path/to/examples/gleam.eyg build --target javascript
```

There is no network in WASI.
The script downloads the Hex packages in `manifest.toml` and checks their checksums before it starts the CLI.

## Format source

[`gleam_format.eyg`](examples/gleam_format.eyg) uses `WasiCall` to wrap the module as a function from source to formatted source.
[`format.eyg`](examples/format.eyg) uses it to format stdin.

```sh
echo 'pub fn main(){1+1}' | eyg run examples/format.eyg
```

## Limits

- Choosing versions needs the network. So a project with dependencies must have a `manifest.toml`,
  and commands such as `add`, `update` and `publish` fail.
- Git dependencies are not supported, and path dependencies must be inside the project.
- Other programs cannot be started. So only the JavaScript target can be built, and `run` and `test` fail.
  `compile-package --target erlang --no-beam` writes Erlang source for a single package.
- `priv` directories are copied and not linked. Delete `build` when changing between this and a native CLI.
- There are no file locks, do not run two builds of a project at the same time.
