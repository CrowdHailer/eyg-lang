# Overlay

This is the core package for building the overlay agents.
It is runtime and platform agnostic and is so far used in the `overlay_web` and `gleam_cli` packages.

It describes
- configuration
- system messages
- tools available

Currently the only tool available is `run` to run some EYG code with side effects.
All actions of an Overlay agent are expected to be conducted by running EYG code.
This allows all side effects to be managed in the same way.

## Configuration

An example [CLI role](../gleam_cli/README.md#agent-roles):

```eyg
let policy = {
  append_file: Pass,
  create_key: Pass,
  cwd: Pass,
  delete_file: Pass,
  env: Pass,
  exec: (_) -> { Mock(Error("Running programs is disabled")) },
  exit: Pass,
  fetch: Pass,
  flip: Pass,
  make_directory: Pass,
  now: Pass,
  random: Pass,
  read_directory: Pass,
  read_file: Pass,
  sleep: Pass,
  standard_error: Pass,
  standard_in: Pass,
  standard_out: (log) -> { Pass(!string_uppercase(log)) },
  wasi_exec: (_) -> { Mock(Error("Running programs is disabled")) },
  write_file: (_) -> { Mock(Error("Writing files is disabled")) }
}
{colour: Blue({}), policy}
```

The overlay harness has no concept of skills or AGENT.md.
Instead because the configuration is fully scriptable it is expected to be implemented as EYG libraries.
The [overlay EYG package](../../eyg_packages/overlay/) has `policy` helpers, i.e. `read_only(roots)` and `allow_all`, and `skills` helpers to load `.agents/skills/*/SKILL.md` files.
It is not yet published so import it by path.

NOTE: in `overlay_web` The llm configuration is provided through the UI.
The policy is provided through the UI but is still an textarea input that accepts a program

### Effect rules and policy gates

The host supplies an explicit mapping from effect labels to rules and matches it
against its available effect interfaces:

- `PolicyField("read_file")` requires a function in the user policy's `read_file`
  field and binds it to the selected interface as `Gated(function)`.
- `Unchecked` includes the interface as `Unrestricted`, without a user gate.
- An effect with no host rule is unavailable. It is excluded from the agent's
  effect descriptions and the harness supplied to type checking, and rejected at runtime.

The CLI's fixed mapping is in
[`rule_mapping`](../touch_grass/src/touch_grass/harness/computer.gleam). `DecodeJSON`, `EYGParse`,
`Hash`, and `Sign` are explicitly unchecked: they deterministically compute from
supplied values. Signing uses supplied key bytes, not an external key store.
`Random`, `Flip`, and `CreateKey` use randomness and require gates; `Exit` changes
process control flow and also requires a gate.
All other selected effects require their configured policy fields; missing a
required field is a configuration error, not permission to run the effect.

Gate functions receive the effect's input and must return:

- `Pass(value)` to decode the input using the selected interface and perform the effect.
- `Mock(value)` to resume the program with a result without performing the effect.

`Exit` returns `Never`, so its gate can use `Pass(status)` to inspect or change the exit code but cannot return a `Mock` value.

Gates are evaluated by the runtime's pure evaluator, which can resolve imports
but cannot perform effects. Gate failures and invalid decisions are returned to
the agent with their debug information.

`policy.interfaces` returns only the decoded policy's selected interfaces. The CLI
checker accepts this harness and builds a closed effect row from it.

### Conventions

The filename defines the role name. Two roles can import the same policy helpers.
Role construction is pure, so use fixed absolute roots instead of `perform CWD({})`.

Secrets can be kept from the agent by adding them to requests in the policy functions.
A fetch policy can check the request origin and if known add an authorization token.
If keeping secrets on the file system the should still be structured, so convention is a `.env.eyg` file that is gitignored.

## System prompt

The default system prompt is in `src/overlay/agent.gleam`.
This uses an example to fetch the syntax guide from the hub.
Using the hub keeps the guide fresh but means it requires network.

## Development

```sh
gleam test
```

## Plans

Add a helper that would check that all env files have the same type.
If possible this would be built in EYG and added to an `entry.eyg` file.
This might require an effect, like EYGParse, but that takes a flat AST and checks it.
A flat representation of types would also be needed.

Add a bedrock client to `overlay_llm`.

Create an `Overlay({llm, policy})` effect available in the CLI.
This would allow users to define scripts and agents of a project in the same `entry.eyg` file.
Benefits are less files, EYG tries to make structuring using the file system optional.
It is potentially not necessary as an Overlay agent could be implemented purely in EYG in the future.
Implementing a pure EYG agent is blocked by their not being `Eval` capabilities.

Limit published reference loading to only trusted publisher, i.e. signatories or trusted content i.e. specific hashes for modules.
This is potentially not an overlay specific capability

Publish the `overlay` EYG package so configs can use `@overlay.policy` and `@overlay.skills` rather than importing by path.
