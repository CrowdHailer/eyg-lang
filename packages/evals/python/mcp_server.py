#!/usr/bin/env python3
"""Architecture B3: the eval is a tool server and the agent is anything that speaks MCP.

The harness does not know the model, the prompt or the loop of the agent, so whole products
can be compared. Give the agent this server and nothing else:

    claude -p "Do the task given by the tools" --mcp-config '{"mcpServers": {"eyg":
      {"command": "./mcp_server.py", "args": ["small/fizzbuzz", "result.json"]}}}'

The agent reads the task with `task`, tries programs with `run` and ends with `submit`.
`submit` can be used once and does not say if the answer is right, the verdict is only
written to the result file.
"""

import json
import pathlib
import sys

from common import FUEL, PACKAGES, ROOT, Eyg, Failure, Task
from dataset import effects, grade
from mock_api import Dnsimple

CODE = {
    "type": "object",
    "properties": {"code": {"type": "string", "description": "EYG source, e.g. !int_add(2, 3)"}},
    "required": ["code"],
}
TOOLS = [
    {"name": "task", "description": "Read the task.", "inputSchema": {"type": "object", "properties": {}}},
    {"name": "run", "description": "Check and run a program, returns its value or the error.", "inputSchema": CODE},
    {"name": "submit", "description": "Hand in the program that returns the answer. You can do this once.", "inputSchema": CODE},
]


class Exam:
    def __init__(self, eyg: Eyg, task: Task, result: pathlib.Path):
        self.eyg, self.task, self.result = eyg, task, result
        self.server = Dnsimple() if (task.directory / "world.eyg").exists() else None
        self.runs = []

    def call(self, name, arguments):
        """The text of the result, a mistake by the agent is also a result."""
        if name == "task":
            return self.task.prompt
        code = arguments.get("code", "")
        if name == "run":
            self.runs.append(code)
            try:
                return repr(self.eyg.run(code, effects(self.task, self.server), fuel=FUEL))[:20_000]
            except Failure as failure:
                return failure.message
        if name == "submit":
            if self.result.exists():
                return "A program was already submitted."
            # Graded from a fresh start, trying things out does not change the answer.
            verdict, detail = grade(self.eyg, self.task, code)
            record = {"task": self.task.name, "verdict": verdict, "detail": detail, "runs": len(self.runs), "code": code}
            self.result.write_text(json.dumps(record, indent=1) + "\n")
            return "Submitted."
        return f"There is no tool called {name}."


def handle(exam: Exam, message):
    """The result of a request, or none for a notification."""
    match message.get("method"):
        case "initialize":
            return {
                "protocolVersion": message["params"]["protocolVersion"],
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "eyg-eval", "version": "0.1.0"},
            }
        case "tools/list":
            return {"tools": TOOLS}
        case "tools/call":
            params = message["params"]
            text = exam.call(params["name"], params.get("arguments") or {})
            return {"content": [{"type": "text", "text": text}]}
        case "ping":
            return {}
    return None


def main(name, result):
    with Eyg(cwd=ROOT) as eyg:
        eyg.prepare(*PACKAGES)
        exam = Exam(eyg, Task(name), pathlib.Path(result))
        for line in sys.stdin:
            message = json.loads(line)
            if "id" not in message:
                continue
            reply = handle(exam, message)
            body = {"error": {"code": -32601, "message": "unknown method"}} if reply is None else {"result": reply}
            print(json.dumps({"jsonrpc": "2.0", "id": message["id"], **body}), flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
