"""What the evals in Python share: tasks, expected values and where programs come from."""

import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).parent.parent
sys.path[:0] = [str(ROOT), str(ROOT.parent / "python_sdk/src")]

import oracle  # noqa: E402
from eyg import COMPUTER, Error, Eyg, Failure, Ok, Tag  # noqa: E402

__all__ = ["COMPUTER", "FUEL", "PACKAGES", "ROOT", "ONCE", "Error", "Eyg", "Failure", "Ok", "Tag", "Task", "programs"]

FUEL = 20_000_000
PACKAGES = ["standard", "json", "http", "aok", "dnsimple"]
ONCE = (
    "Answer with one call to run: a complete program that works out the answer and returns it "
    "as its value. Do not work out the answer yourself, a program with the answer written in it "
    "is marked as wrong. You will not see the result or get a second call."
)


class Task:
    def __init__(self, name: str):
        self.name = name
        self.directory = ROOT / "tasks" / name

    @property
    def prompt(self) -> str:
        return (self.directory / "prompt.md").read_text().strip()

    @property
    def expected(self):
        """The answer worked out in Python, there is no need to write it as EYG."""
        answer = oracle.ORACLES[self.name](lambda path: (self.directory / "files" / path).read_text())
        return as_eyg(answer)

    @property
    def inputs(self):
        return oracle.INPUTS.get(self.name)

    def file(self, path: str) -> bytes | None:
        found = self.directory / "files" / path
        inside = found.resolve().is_relative_to((self.directory / "files").resolve())
        return found.read_bytes() if inside and found.is_file() else None

    def children(self, path: str):
        found = self.directory / "files" / path
        if not found.is_dir():
            return Error("No such file or directory")
        entries = sorted(found.iterdir())
        return Ok([
            {"name": e.name, "type": Tag("Directory") if e.is_dir() else Tag("File", {"size": e.stat().st_size})}
            for e in entries
        ])


def as_eyg(value):
    """The value as `eyg.run` returns it."""
    match value:
        case bool():
            return Tag(str(value))
        case oracle.Tag():
            return Tag(value.label, as_eyg(value.value))
        case dict():
            return {key: as_eyg(item) for key, item in value.items()}
        case list() | tuple():
            return [as_eyg(item) for item in value]
    return value


def programs(path):
    """The programs in the results of `gleam run -- run`, so every architecture grades the same."""
    for line in pathlib.Path(path).read_text().splitlines():
        row = json.loads(line)
        if row["code"]:
            yield row
