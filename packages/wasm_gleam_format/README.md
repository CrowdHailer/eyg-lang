# Gleam formatter for WasmCall

The formatter from Gleam v1.19.2 as a WebAssembly module with no imports.
It is called with the `WasmCall` effect, there is no Gleam binary, file access or WASI.

Install Rust through rustup and Clang with WebAssembly support, then build the module.

```sh
./build.sh
```

[`gleam_format.eyg`](examples/gleam_format.eyg) wraps the module as a function from source to formatted source.
[`format.eyg`](examples/format.eyg) uses it to format stdin.

```sh
echo 'pub fn main(){1+1}' | eyg run examples/format.eyg
```

## Exporting a function

[`src/lib.rs`](src/lib.rs) exports `alloc` and `format`, using the
[calling convention](../touch_grass/src/touch_grass/wasm_call.gleam) for `WasmCall`.
Source that does not parse is a normal result, so the output starts with a line that is `ok` or `error`.
