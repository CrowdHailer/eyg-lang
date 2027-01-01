# EYG for Python

Check and run EYG programs from Python. It starts one `eyg rpc` process, so the [CLI](../gleam_cli/) needs to be installed. There are no other dependencies.

```python
from eyg import COMPUTER, Eyg, Error, Failure, Ok

with Eyg() as eyg:
    eyg.run("!int_add(1, 2)")  # 3

    # Answer effects with functions, `COMPUTER` lets the computer do it.
    eyg.run('perform Env("HOME")', {"Env": lambda name: Ok("/"), "ReadFile": COMPUTER})

    # An EYG function can be called from Python.
    double = eyg.run("(x) -> { !int_add(x, x) }")
    double(21)  # 42

    try:
        eyg.check('!int_add(1, "2")')
    except Failure as failure:
        print(failure.kind, failure.message)
```

Records are dictionaries, binaries are `bytes` and tags are `Tag(label, value)`. An effect that has no answer stops the program.

## Development

```sh
PYTHONPATH=src python3 -m unittest discover tests
```
