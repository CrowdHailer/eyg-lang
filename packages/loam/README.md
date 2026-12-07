# loam

The abstraction layer for an application running on a personal computer or server (not browser or embedded).
This package includes a `system.Effect` abstraction that models all side effects as data and allows for safe testing.

## Execution

`loam/execute` evaluates EYG and resolves imports using `system.Effect`.
Run the resulting effect with `system.run` or `sandbox.run`.
`pure_loop` resolves imports but rejects unhandled program effects.
`loam/source.normalize_input` resolves file inputs against an explicit working directory.

`loam/wasm` runs WebAssembly (WASI) commands for the `RunWasm` effect, see its module documentation.
`system.run` runs them in a Worker with a timeout, `sandbox.run` runs them in the same thread with no time limit.

## Development

```sh
gleam test
```
