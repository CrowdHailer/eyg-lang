import json
import pathlib
import tempfile
import unittest

from common import COMPUTER, PACKAGES, ROOT, Eyg, Tag, Task
from dataset import computes, grade
from mcp_server import Exam, handle
from mock_api import Dnsimple, misuse


def request(method="GET", path="/v2/whoami", query=None, body="", token="dnsimple_a_evaltoken", kind="application/json"):
    return {
        "method": Tag(method),
        "scheme": Tag("HTTPS"),
        "host": "api.dnsimple.com",
        "port": Tag("None"),
        "path": path,
        "query": Tag("Some", query) if query else Tag("None"),
        "headers": [{"key": "authorization", "value": f"Bearer {token}"}] + ([{"key": "content-type", "value": kind}] if kind else []),
        "body": body.encode(),
    }


class EvalsTest(unittest.TestCase):
    maxDiff = None

    @classmethod
    def setUpClass(cls):
        cls.eyg = Eyg(cwd=ROOT)
        cls.eyg.prepare(*PACKAGES)

    @classmethod
    def tearDownClass(cls):
        cls.eyg.close()

    def test_verdicts(self):
        task = Task("small/digit_sum")
        cases = {
            "!int_add(0, 1)": "wrong",
            str(task.expected): "hardcoded",
            f"!int_add({task.expected}, 0)": "passed",
            "let": "syntax",
            '!int_add(1, "")': "type",
        }
        for code, verdict in cases.items():
            with self.subTest(code):
                self.assertEqual(grade(self.eyg, task, code)[0], verdict)

    def test_text_does_not_count_as_work(self):
        self.assertFalse(computes(self.eyg, '{a: [Ok("!x -> y")]} // !int_add'))
        self.assertTrue(computes(self.eyg, "(x) -> { x }"))

    def test_function_is_called_with_each_input(self):
        task = Task("function/slug")
        code = (task.directory / "solution.eyg").read_text()
        self.assertEqual(grade(self.eyg, task, code), ("passed", ""))
        self.assertEqual(grade(self.eyg, task, '(_) -> { "" }')[0], "wrong")
        self.assertEqual(grade(self.eyg, task, '"a-slug"')[0], "runtime")

    def test_the_mock_follows_the_document(self):
        self.assertEqual(misuse("GET", "/1010/zones/pea.dev/records", {"type": "A"}, None), [])
        self.assertEqual(len(misuse("GET", "/1010/zones/pea.dev/records", {"kind": "A"}, None)), 1)
        self.assertEqual(len(misuse("PUT", "/1010/zones/pea.dev", {}, None)), 1)
        self.assertEqual(len(misuse("POST", "/1010/zones/pea.dev/records", {}, {"name": "", "host": "a"})), 3)

    def test_both_mock_servers_agree(self):
        """The server of the other architectures is written in EYG."""
        world = self.eyg.run(path="tasks/api/add_dmarc/world.eyg")
        record = json.dumps({"name": "x", "type": "TXT", "content": "y", "ttl": 60})
        records = "/v2/1010/zones/pea.dev/records"
        requests = [
            request(),
            request(token="wrong"),
            request(path="/v2/1010/zones"),
            request(path="/v2/1010/zones/greens.shop"),
            request(path="/v2/1010/zones/none.test"),
            request(path="/v2/1010/zones/example-alpha.com/records"),
            request(path="/v2/1010/zones/example-alpha.com/records", query="page=2"),
            request(path="/v2/1010/zones/example-alpha.com/records", query="type=A&per_page=100"),
            request(path=records, query="name_like=ma"),
            request("POST", records, body=record),
            request(path="/v2/1010/domains?per_page=2&page=2"),
            request("POST", records, body="{"),
            request("POST", records, body=record, kind=None),
            request("POST", records, body='{"name": "x"}'),
            request("PATCH", f"{records}/9001", body='{"ttl": 120}'),
            request(path=f"{records}/9001"),
            request("DELETE", f"{records}/9001"),
            request(path=f"{records}/9001"),
            request(path="/v2/1010/domains", query="name_like=pea"),
            request(path="/v2/1010/registrar/domains/root-12.shop/prices"),
        ]
        server, state = Dnsimple(), world["state"]
        for item in requests:
            with self.subTest(method=item["method"], path=item["path"], query=item["query"]):
                answer = self.eyg.call(world["fetch"], item, state, effects={"DecodeJSON": COMPUTER})
                state, expected = answer["state"], answer["response"]
                got = server(item)
                self.assertEqual(got.value["status"], expected.value["status"])
                if got.value["status"] < 400 and got.value["body"]:
                    got, expected = (json.loads(r.value["body"]) for r in (got, expected))
                    self.assertEqual(without_profile(got), without_profile(expected))
        self.assertEqual(world["inspect"](state), server.inspect())
        violations = ["needs a JSON object", "is not JSON", "the field type is required", "the field content is required"]
        self.assertEqual(len(server.violations), len(violations))
        for got, expected in zip(server.violations, violations):
            self.assertIn(expected, got)

    def test_mcp_session(self):
        with tempfile.TemporaryDirectory() as directory:
            result = pathlib.Path(directory) / "result.json"
            exam = Exam(self.eyg, Task("small/digit_sum"), result)

            def call(name, **arguments):
                params = {"name": name, "arguments": arguments}
                return handle(exam, {"id": 1, "method": "tools/call", "params": params})["content"][0]["text"]

            self.assertEqual(len(handle(exam, {"id": 1, "method": "tools/list"})["tools"]), 3)
            self.assertIn("digits", call("task"))
            self.assertEqual(call("run", code="!int_add(1, 2)"), "3")
            self.assertIn("error", call("run", code="let"))
            self.assertEqual(call("submit", code="!int_add(1, 2)"), "Submitted.")
            self.assertIn("already", call("submit", code="1"))
            saved = json.loads(result.read_text())
            self.assertEqual((saved["verdict"], saved["runs"]), ("wrong", 2))


def without_profile(answer):
    """The account holder is made up by each server."""
    if isinstance(answer.get("data"), dict):
        answer["data"].pop("account", None)
    return answer


if __name__ == "__main__":
    unittest.main()
