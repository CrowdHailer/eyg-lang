# sdk

Build tools for EYG in EYG. A tool can write, check and run programs and work with a coding agent.

There is no eval in EYG, other programs run in the `eyg` command using the `Exec` effect.

```eyg
let {source, cli} = import "<path to>/eyg_packages/sdk/index.eyg"

// Compare two programs without reading their output.
let same = source.program([
  source.given("a", "!int_add(1, 2)"),
  source.given("b", "3")
], "!equal(a({}), b({}))")
cli.evaluate(cli.command("/work"), same)
```

- `source` writes programs around other code and tells if a program computes its value.
- `cli` checks, evaluates and runs code, each returns `Ok(output)` or `Error(output)`.
  Code runs in the directory given to `cli.command`, use `perform CWD({})` for the current one.
  Use `cli.limit(command, seconds)` for code that may not end and `cli.run_with_policy` with the path of `sealed.eyg` for code that is not trusted.
- `llm` gets completions from Ollama with the `run` tool of the coding agent.
- `agent.work(config, prompt, execute)` is a coding agent, `execute` decides how its code runs.

See [evals in EYG](../../packages/evals/eyg) for programs using this package.
