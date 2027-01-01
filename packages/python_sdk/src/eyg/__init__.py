"""Check and run EYG programs from Python.

    with Eyg() as eyg:
        eyg.run("!int_add(1, 2)")                                    # 3
        eyg.run('perform Env("HOME")', {"Env": lambda name: Ok("/")})

Programs run in the `eyg` command. Each effect a program performs is answered by a Python
function, by the computer or not at all.
"""

import base64
import itertools
import json
import subprocess
from dataclasses import dataclass
from typing import Any, Callable, Mapping

__all__ = ["COMPUTER", "Error", "Eyg", "Failure", "Function", "Ok", "Some", "Tag"]


@dataclass(frozen=True)
class Tag:
    """A tagged value, `Ok(1)` is `Tag("Ok", 1)`."""

    label: str
    value: Any = None

    def __post_init__(self):
        if self.value is None:
            object.__setattr__(self, "value", {})


def Ok(value=None):
    return Tag("Ok", value)


def Error(reason=None):
    return Tag("Error", reason)


def Some(value):
    return Tag("Some", value)


COMPUTER = object()
"""Let the computer running `eyg` perform the effect."""


class Failure(Exception):
    """A program had no value, `kind` is syntax, type, runtime or out_of_fuel."""

    def __init__(self, kind: str, message: str):
        super().__init__(message)
        self.kind = kind
        self.message = message


class Function:
    """An EYG function, call it as any other function. It can not perform effects."""

    def __init__(self, eyg: "Eyg", id: int):
        self._eyg = eyg
        self._id = id

    def __call__(self, *arguments):
        return self._eyg.call(self, *arguments)


class Eyg:
    """A running `eyg rpc` process."""

    def __init__(self, command=("eyg",), cwd=None, env=None):
        self._process = subprocess.Popen(
            [*command, "rpc"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            cwd=cwd,
            env=env,
            text=True,
            encoding="utf-8",
        )
        self._ids = itertools.count(1)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self._process.stdin.close()
        self._process.wait()
        self._process.stdout.close()

    def prepare(self, *packages: str) -> None:
        """Load the latest release of packages, so that programs need no network for them."""
        self._request("prepare", {"packages": packages}, {})

    def check(self, code: str | None = None, *, path: str | None = None) -> str:
        """The type of a program."""
        return self._request("check", _source(code, path), {})["type"]

    def run(
        self,
        code: str | None = None,
        effects: Mapping[str, Any] = {},
        *,
        path: str | None = None,
        check: bool = True,
        fuel: int | None = None,
    ) -> Any:
        """The value of a program.

        `effects` has a function or `COMPUTER` for the name of each effect that is available.
        """
        params = {**_source(code, path), "check": check, "effects": _by(effects)}
        if fuel is not None:
            params["fuel"] = fuel
        return self._decode(self._request("run", params, effects)["value"])

    def call(self, function: Function, *arguments, effects: Mapping[str, Any] = {}) -> Any:
        params = {
            "function": _encode(function),
            "arguments": _encode(list(arguments)),
            "effects": _by(effects),
        }
        return self._decode(self._request("call", params, effects)["value"])

    def _request(self, method, params, effects):
        id = next(self._ids)
        self._send({"id": id, "method": method, "params": params})
        while True:
            message = self._receive()
            if "method" in message:
                params = message["params"]
                handler: Callable = effects[params["label"]]
                # The handler can use this connection before it returns.
                value = handler(self._decode(params["input"]))
                self._send({"id": message["id"], "result": {"value": _encode(value)}})
            elif "error" in message:
                raise RuntimeError(message["error"]["message"])
            else:
                assert message["id"] == id
                result = message["result"]
                if "failure" in result:
                    raise Failure(**result["failure"])
                return result

    def _send(self, message):
        self._process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        self._process.stdin.flush()

    def _receive(self):
        line = self._process.stdout.readline()
        if not line:
            raise RuntimeError("eyg stopped")
        return json.loads(line)

    def _decode(self, data):
        match data:
            case {"$tag": label}:
                return Tag(label, self._decode(data["value"]))
            case {"$binary": encoded}:
                return base64.b64decode(encoded)
            case {"$function": id}:
                return Function(self, id)
            case dict():
                return {label: self._decode(value) for label, value in data.items()}
            case list():
                return [self._decode(item) for item in data]
        return data


def _encode(value):
    match value:
        # A bool is an int in Python.
        case bool():
            return {"$tag": str(value), "value": {}}
        case int() | str():
            return value
        case None:
            return {}
        case bytes():
            return {"$binary": base64.b64encode(value).decode()}
        case Tag():
            return {"$tag": value.label, "value": _encode(value.value)}
        case Function():
            return {"$function": value._id}
        case dict():
            return {label: _encode(item) for label, item in value.items()}
        case list() | tuple():
            return [_encode(item) for item in value]
    raise TypeError(f"{type(value).__name__} is not an EYG value")


def _source(code, path):
    if (code is None) == (path is None):
        raise TypeError("give either code or path")
    return {"path": path} if code is None else {"code": code}


def _by(effects):
    return {
        label: "computer" if handler is COMPUTER else "client"
        for label, handler in effects.items()
    }
