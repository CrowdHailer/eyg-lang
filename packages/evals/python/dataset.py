#!/usr/bin/env python3
"""Architecture B1: a loop over a dataset in Python.

The expected value is a Python value and files are read by Python functions, so a task is a
prompt and a function. `eyg rpc` stays running and nothing is written to disk.

    ./dataset.py runs/latest.jsonl       grade programs from a run
    ./dataset.py --solutions [tier]      grade the reference solutions
"""

import json
import re
import sys

from common import COMPUTER, FUEL, PACKAGES, ROOT, Error, Eyg, Failure, Ok, Task, programs
from mock_api import Dnsimple


def computes(eyg: Eyg, code: str) -> bool:
    """A program of only literals, records, lists and tags has its answer written in it."""
    text = re.sub(r'"(\\.|[^"\\])*"|//[^\n]*', '""', code)
    return re.search(r"->|![a-z]|perform |@|import |#", text) is not None


def effects(task: Task, server):
    written = {}

    def write(input):
        written[input["path"].removeprefix("./")] = input["contents"]
        return Ok()

    def read(input):
        content = written.get(input["path"].removeprefix("./")) or task.file(input["path"])
        if content is None:
            return Error("No such file or directory")
        return Ok(content[input["offset"] : input["offset"] + input["limit"]])

    return {
        "ReadFile": read,
        "ReadDirectory": task.children,
        "WriteFile": write,
        "StandardOut": lambda text: None,
        "StandardError": lambda text: None,
        "Now": lambda _: 0,
        "DecodeJSON": COMPUTER,
        "EYGParse": COMPUTER,
        "Hash": COMPUTER,
        "Fetch": server or (lambda _: Error("offline")),
    }


def grade(eyg: Eyg, task: Task, code: str) -> tuple[str, str]:
    server = Dnsimple() if (task.directory / "world.eyg").exists() else None
    try:
        value = eyg.run(code, effects(task, server), fuel=FUEL)
        if task.inputs is not None:
            if not callable(value):
                return "runtime", "the program did not return a function"
            value = [value(input) for input in task.inputs]
    except Failure as failure:
        return failure.kind, failure.message
    expected = task.expected
    if isinstance(expected, dict) and "world" in expected:
        value = {"value": value, "world": server.inspect()}
    if value != expected:
        return "wrong", repr(value)[:600]
    return ("passed", "") if computes(eyg, code) else ("hardcoded", "")


def main(arguments):
    with Eyg(cwd=ROOT) as eyg:
        eyg.prepare(*PACKAGES)
        if arguments[:1] == ["--solutions"]:
            paths = sorted((ROOT / "tasks").glob(f"{(arguments[1:] or ['*'])[0]}/*/solution.eyg"))
            rows = [{"task": f"{p.parent.parent.name}/{p.parent.name}", "code": p.read_text()} for p in paths]
        else:
            rows = programs(arguments[0])
        failed = 0
        for row in rows:
            verdict, detail = grade(eyg, Task(row["task"]), row["code"])
            failed += verdict != "passed"
            print(json.dumps({"task": row["task"], "model": row.get("model"), "verdict": verdict, "detail": detail}))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
