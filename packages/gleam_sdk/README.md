# eyg_sdk

Parse, check and run EYG programs and agents from a Gleam program. The [CLI](../gleam_cli/) is built with this package.

Nothing here touches the outside world. A function that needs the world returns a `loam/system.Effect`, run it for real with `system.run` or in memory with `sandbox.run`.

```gleam
import eyg/sdk
import loam/system

pub fn main() {
  let session = sdk.new("/work")
  system.run(sdk.check_and_run(session, "!int_add(1, 2)"))
}
```

| Function | Use it to |
|---|---|
| `check_and_run` | run a program the way the coding agent does, with the effects of the computer |
| `evaluate` | get the value of a program that performs no effects |
| `drive` | answer every effect with your own function that keeps state, for example to mock a server |
| `start`, `call` | step through a program, it stops at each effect |
| `agent.run` | work with a model until it stops calling tools, you choose how its code runs |
| `protocol.handle` | serve the same things to other languages over JSON-RPC, this is `eyg rpc` |

A session has `fuel`, the number of steps a program can take. Code written by a model often never ends, and a count of steps gives the same result on every computer.

There are also SDKs for [Python](../python_sdk/) and [EYG](../../eyg_packages/sdk/).

## Development

```sh
gleam test
```
