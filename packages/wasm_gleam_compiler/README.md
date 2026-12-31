# Gleam compiler for WASI

A WASI command that wraps the `gleam-core` and `gleam-format` libraries from Gleam v1.19.2.

Install Rust through rustup and Clang with WebAssembly support, then build the module.

```sh
./build.sh
```

[`gleam_format.eyg`](examples/gleam_format.eyg) uses `WasiCall` to wrap the module as a function from source to formatted source.
[`format.eyg`](examples/format.eyg) uses it to format stdin.

```sh
echo 'pub fn main(){1+1}' | eyg run examples/format.eyg
```

## Commands

`WasiCall` has no file system, so only `gleam format --stdin` can be used with it.
The other commands need a host that provides a project directory as `/`.

```text
gleam format --stdin               format source from stdin to stdout
gleam format                       format every module in /src in place
gleam compile [javascript|erlang]  compile /src into /build (JavaScript by default)
```
