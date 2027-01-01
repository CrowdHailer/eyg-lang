import unittest

from eyg import COMPUTER, Error, Eyg, Failure, Ok, Tag


class EygTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.eyg = Eyg()

    @classmethod
    def tearDownClass(cls):
        cls.eyg.close()

    def test_values(self):
        code = '{n: -1, s: "é\\n", l: [Ok({}), Error("x")], b: !string_to_binary("a")}'
        expected = {"n": -1, "s": "é\n", "l": [Ok(), Error("x")], "b": b"a"}
        self.assertEqual(self.eyg.run(code), expected)
        identity = self.eyg.run("(x) -> { x }")
        self.assertEqual(identity(expected), expected)
        self.assertEqual(identity(True), Tag("True"))

    def test_check(self):
        self.assertEqual(self.eyg.check("!int_add(1)"), "(Integer) -> Integer")

    def test_failures(self):
        cases = {"let": "syntax", '!int_add(1, "")': "type", "perform Now({})": "runtime"}
        for code, kind in cases.items():
            with self.subTest(code), self.assertRaises(Failure) as caught:
                self.eyg.run(code)
            self.assertEqual(caught.exception.kind, kind)

    def test_fuel(self):
        with self.assertRaises(Failure) as caught:
            self.eyg.run("!fix((self, x) -> { self(x) })(1)", fuel=1000)
        self.assertEqual(caught.exception.kind, "out_of_fuel")

    def test_answer_effects(self):
        written = []
        effects = {"StandardOut": written.append, "Env": lambda name: Tag("Some", name * 2)}
        code = 'let _ = perform StandardOut("hi") perform Env("a")'
        self.assertEqual(self.eyg.run(code, effects), Tag("Some", "aa"))
        self.assertEqual(written, ["hi"])

    def test_computer_answers_effects(self):
        self.assertGreater(self.eyg.run("perform Now({})", {"Now": COMPUTER}), 0)

    def test_call_eyg_while_answering_an_effect(self):
        double = self.eyg.run("(x) -> { !int_multiply(x, 2) }")
        effects = {"Now": lambda _: double(21)}
        self.assertEqual(self.eyg.run("perform Now({})", effects), 42)

    def test_invalid_value_is_an_error(self):
        with self.assertRaises(TypeError):
            self.eyg.run("perform Now({})", {"Now": lambda _: 1.5})


if __name__ == "__main__":
    unittest.main()
