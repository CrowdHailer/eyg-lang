# EYG evals

Measure how well language models write EYG, and compare the prompts of the coding agent.

Every task has one value as its outcome. A program passes when it returns that value, so there is no judge and no partial score.

```sh
export OLLAMA_API_KEY=...
gleam run -- run --model gpt-oss:20b,gpt-oss:120b --task small --prompt shipped,prompts/original.md
gleam run -- report runs/latest.jsonl
gleam run -- check
```

`--how one-shot` grades the first program, it measures the prompt. `--how agentic` lets the model see results and try again, it measures the agent.
`--how repair` is the same but starts from a program in `mistakes`, as if the model had just written it. Every attempt begins with an error, so it measures the error messages.
Completions are kept in `recordings`, so changing how a program is graded does not ask the model again.
A run ends by saying how many requests it made, a prompt that has been used before is replayed. To compare two prompts give both to one run with `--samples 3`, one attempt for each task is not enough to choose between good prompts.

## Score

A task passes or fails, but good prompts pass nearly every task so the number of passes does not separate them. The score is what a solved task costs:

| Column | Meaning |
|---|---|
| `loops` | programs the model wrote |
| `output` | tokens the model wrote |
| `tokens` | tokens written and read, the prompt and the conversation are read again in every loop |

Each is everything that was spent, failures included, divided by the number of solved tasks. Giving up early does not look cheap and a slow success does not look good.
Use `--how agentic` for loops. With `--how one-shot` the numbers are for a model that starts again after each failure without seeing the error.

When there is more than one prompt the report also has each of them as a part of the cost of the first, for example `0.85 (0.75 to 0.97)`. Only tasks that both prompts did are used and each task has the same weight. There is no evidence of a difference when 1 is within the interval.
The last part of the report says how many loops and tokens ended in each kind of error.

An attempt that the provider did not finish is counted as `lost` and is not a part of the score.

## Tasks

A task is a directory in `tasks/<tier>/<name>`.

| File | Use |
|---|---|
| `prompt.md` | what the model is asked |
| `expected.eyg` | the value, written by `oracle.py` |
| `solution.eyg` | a program that passes, this shows that the task is possible |
| `files/` | files that the program can read |
| `inputs.eyg` | the program returns a function, it is called with each of these inputs |
| `mistakes/` | programs that models wrote for the task, each has a syntax or type mistake |
| `world.eyg` | a server that answers `Fetch`, with an optional `inspect` function that adds its final state to the outcome |

The tiers are `small`, `medium`, `large`, `function` with hidden inputs, `api` with a mock server of a real API, and `agent` for tasks that need more than one program.

To add a task write `prompt.md`, add a function to `oracle.py` that works out the answer in Python and run `python3 oracle.py`.
The answer never comes from EYG, so a mistake in the language or a library is not a part of what is expected.

Rules that keep an eval useful:

- State the shape of the result, otherwise the eval measures guessing.
- Ask for one value that proves all of the work, for example the number of steps with the output of a machine.
- Ask for a function and call it with hidden inputs when the work is an interpreter or a parser. A model that sees the only input can translate it by hand, the value is right but the work is not done.
- Put more data in files than a model can work out in its head. A program with the answer written in it is graded as `hardcoded`.
- Ask for a value that depends on the final state of a server and not on what one program did. An agent that has made the changes in one program can still work it out in the next.
- Say which program is the answer when a model can run more than one. Good agents check their work after they have solved a task.
- Limit steps and not time. Programs that never end are common and a limit in seconds depends on the computer.

## Architectures

All of them grade the same tasks.

| SDK | Architecture | Use it to |
|---|---|---|
| [Gleam](../gleam_sdk/) | `attempt.one_shot` | compare prompts |
| | `attempt.agentic` | measure the agent, files and servers keep their changes between programs |
| | `attempt.repair` | compare error messages |
| | `recording` | replay completions to test a change to grading without a model |
| [Python](../python_sdk/) | `python/dataset.py` | grade a list of programs, the answers are Python values |
| | `python/mock_api.py` | use a mock server that checks each request with the OpenAPI document |
| | `python/mcp_server.py` | give the tasks to any agent that supports MCP |
| [EYG](../../eyg_packages/sdk/) | `eyg/expression.eyg` | grade an expression by writing one program that compares it with the answer |
| | `eyg/world.eyg` | answer effects with handlers written in EYG |
| | `eyg/function.eyg` | compare a function with a reference for many inputs |

## Development

```sh
gleam test
python3 oracle.py --check
cd python && python3 -m unittest test_evals
```

The Python and EYG architectures use the `eyg` command.
