#!/usr/bin/env python3
"""Independent answers for every task.

An eval is only as good as its expected value, so each one is computed here without using EYG.

    ./oracle.py           write tasks/*/*/expected.eyg
    ./oracle.py --check   fail if a committed expected value differs
"""

import collections
import datetime
import heapq
import json
import math
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).parent / "tasks"
ORACLES = {}


def task(name):
    def register(function):
        ORACLES[name] = function
        return function

    return register


class Tag:
    def __init__(self, label, value=None):
        self.label, self.value = label, {} if value is None else value


def eyg(value):
    """Write a Python value as EYG source."""
    if isinstance(value, bool):
        return "True({})" if value else "False({})"
    if isinstance(value, int):
        assert abs(value) < 2**53, value
        return str(value)
    if isinstance(value, str):
        escaped = value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")
        return f'"{escaped}"'
    if isinstance(value, (list, tuple)):
        return "[" + ", ".join(map(eyg, value)) + "]"
    if isinstance(value, dict):
        return "{" + ", ".join(f"{key}: {eyg(item)}" for key, item in value.items()) + "}"
    if isinstance(value, Tag):
        return f"{value.label}({eyg(value.value)})"
    raise TypeError(value)


# ---------------------------------------------------------------- small


@task("small/sum_even_squares")
def _(read):
    return sum(n * n for n in range(1, 101) if n % 2 == 0)


@task("small/fizzbuzz")
def _(read):
    return " ".join("FizzBuzz" if n % 15 == 0 else "Fizz" if n % 3 == 0 else "Buzz" if n % 5 == 0 else str(n) for n in range(1, 21))


@task("small/lcm_range")
def _(read):
    return math.lcm(*range(1, 21))


@task("small/fibonacci")
def _(read):
    a, b = 0, 1
    for _ in range(70):
        a, b = b, a + b
    return a


@task("small/count_primes")
def _(read):
    return sum(1 for n in range(2, 500) if all(n % d for d in range(2, n)))


@task("small/palindrome_numbers")
def _(read):
    return sum(1 for n in range(1, 2000) if str(n) == str(n)[::-1])


@task("small/digit_sum")
def _(read):
    return sum(map(int, str(2**50)))


@task("small/collatz")
def _(read):
    def length(n):
        count = 1
        while n != 1:
            n = n // 2 if n % 2 == 0 else 3 * n + 1
            count += 1
        return count

    start = max(range(1, 200), key=lambda n: (length(n), -n))
    return {"start": start, "length": length(start)}


@task("small/word_frequency")
def _(read):
    words = re.findall(r"[a-z]+", "The cat sat on the mat. The dog, seeing the cat, sat by the door!".lower())
    word, count = collections.Counter(words).most_common(1)[0]
    return {"word": word, "count": count}


def roman(n):
    out = ""
    for value, text in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]:
        while n >= value:
            out, n = out + text, n - value
    return out


@task("small/to_roman")
def _(read):
    return [roman(n) for n in [1994, 3549, 444, 8]]


@task("small/from_roman")
def _(read):
    return [next(n for n in range(1, 4000) if roman(n) == text) for text in ["MCMXCIV", "XLII", "CDXLIV", "MMXXVI"]]


@task("small/caesar")
def _(read):
    def shift(c):
        for base in (65, 97):
            if base <= ord(c) < base + 26 and c.isascii():
                return chr(base + (ord(c) - base + 7) % 26)
        return c

    return "".join(map(shift, "Hello, World! xyz"))


@task("small/run_length")
def _(read):
    return "".join(f"{len(m.group(0))}{m.group(1)}" for m in re.finditer(r"(.)\1*", "aaabccddddde"))


@task("small/balanced_brackets")
def _(read):
    def ok(text):
        stack = []
        for c in text:
            if c in "([{":
                stack.append(c)
            elif not stack or stack.pop() + c not in ("()", "[]", "{}"):
                return False
        return not stack

    return [ok(t) for t in ["([]{})", "([)]", "((", "", "}{", "{[()()]}"]]


@task("small/matrix_multiply")
def _(read):
    a, b = [[1, 2, 3], [4, 5, 6]], [[7, 8], [9, 10], [11, 12]]
    return [[sum(x * y for x, y in zip(row, column)) for column in zip(*b)] for row in a]


@task("small/hexadecimal")
def _(read):
    return [format(n, "x") for n in [48879, 255, 4096, 0]]


@task("small/sort_numbers")
def _(read):
    return sorted([42, -7, 19, 0, 88, -7, 3, 56, -31, 12, 99, 1, 64, -2, 27])


@task("small/dedupe")
def _(read):
    return list(dict.fromkeys([3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9]))


@task("small/adult_names")
def _(read):
    people = [("Ada", 36), ("Ben", 17), ("Cleo", 18), ("Dev", 9), ("Eve", 64)]
    return ", ".join(name.upper() for name, age in people if age >= 18)


@task("small/max_subarray")
def _(read):
    xs = [-2, 1, -3, 4, -1, 2, 1, -5, 4, 3, -9, 6]
    return max(sum(xs[i:j]) for i in range(len(xs)) for j in range(i + 1, len(xs) + 1))


@task("small/two_sum")
def _(read):
    xs = [11, 15, 2, 7, 30, 21, 4]
    return next({"first": i, "second": j} for i in range(len(xs)) for j in range(i + 1, len(xs)) if xs[i] + xs[j] == 25)


@task("small/leap_years")
def _(read):
    return sum(1 for y in range(1890, 2111) if (y % 4 == 0 and y % 100 != 0) or y % 400 == 0)


@task("small/day_of_week")
def _(read):
    return [datetime.date(*d).strftime("%A") for d in [(2000, 1, 1), (1969, 7, 20), (2024, 2, 29)]]


@task("small/title_case")
def _(read):
    return " ".join(w[0].upper() + w[1:].lower() for w in "the qUICK brown foX jumps".split(" "))


@task("small/anagram_groups")
def _(read):
    groups = {}
    for word in ["listen", "silent", "rat", "tar", "enlist", "art", "dog"]:
        groups.setdefault("".join(sorted(word)), []).append(word)
    return list(groups.values())


@task("small/coin_change")
def _(read):
    ways = [1] + [0] * 50
    for coin in [1, 2, 5, 10, 20, 50]:
        for n in range(coin, 51):
            ways[n] += ways[n - coin]
    return ways[50]


@task("small/perfect_numbers")
def _(read):
    return [n for n in range(1, 500) if sum(d for d in range(1, n) if n % d == 0) == n]


@task("small/triangles")
def _(read):
    return sum(1 for a in range(1, 120) for b in range(a, 120) if 120 - a - b >= b and a * a + b * b == (120 - a - b) ** 2)


@task("small/integer_sqrt")
def _(read):
    return math.isqrt(90000000012345)


@task("small/mod_pow")
def _(read):
    return pow(7, 222, 1000003)


@task("small/hamming")
def _(read):
    return sum(a != b for a, b in zip("GAGCCTACTAACGGGAT", "CATCGTAATGACGGCCT"))


@task("small/pascal_row")
def _(read):
    return [math.comb(12, k) for k in range(13)]


@task("small/second_largest")
def _(read):
    return sorted({5, 12, 12, 9, 3, 11, 12, 11})[-2]


@task("small/tagged_operations")
def _(read):
    value = 7
    for op in [("Add", 5), ("Multiply", 3), ("Negate",), ("Subtract", 4), ("Multiply", -2)]:
        value = {"Add": lambda n: value + n, "Subtract": lambda n: value - n, "Multiply": lambda n: value * n, "Negate": lambda: -value}[op[0]](*op[1:])
    return value


@task("small/collect_effect")
def _(read):
    return {"lines": ["start", "item 1", "item 2", "item 3", "end"], "value": 6}


@task("small/counter_effect")
def _(read):
    return {"ids": [100, 101, 102], "next": 103}


@task("small/csv_line")
def _(read):
    return ["7", "Smith, John", 'the "big" one', "", "end"]


@task("small/luhn")
def _(read):
    def ok(text):
        digits = [int(c) for c in reversed(text)]
        return (sum(digits[0::2]) + sum(sum(divmod(2 * d, 10)) for d in digits[1::2])) % 10 == 0

    return [ok(t) for t in ["4539148803436467", "8273123273520569", "79927398713", "0"]]


@task("small/binary_text")
def _(read):
    return "".join(chr(int(b, 2)) for b in "01000101 01011001 01000111 00100001".split())


@task("small/popcount")
def _(read):
    return [bin(n).count("1") for n in [0, 1, 255, 1023, 1000000]]


@task("small/stock_profit")
def _(read):
    xs = [9, 11, 8, 5, 7, 10, 3, 6, 9, 4, 8]
    return max(xs[j] - xs[i] for i in range(len(xs)) for j in range(i, len(xs)))


@task("small/spiral")
def _(read):
    m, out = [list(range(r * 4 + 1, r * 4 + 5)) for r in range(4)], []
    while m:
        out += m.pop(0)
        m = [list(r) for r in zip(*m)][::-1]
    return out


@task("small/happy_numbers")
def _(read):
    def happy(n):
        seen = set()
        while n != 1 and n not in seen:
            seen.add(n)
            n = sum(int(c) ** 2 for c in str(n))
        return n == 1

    return sum(map(happy, range(1, 101)))


@task("small/look_and_say")
def _(read):
    text = "1"
    for _ in range(7):
        text = "".join(f"{len(m.group(0))}{m.group(1)}" for m in re.finditer(r"(.)\1*", text))
    return text


@task("small/reverse_words")
def _(read):
    return " ".join(w[::-1] for w in "stressed desserts live on".split(" "))


@task("small/inner_join")
def _(read):
    users = [(1, "Ada"), (2, "Ben"), (3, "Cleo")]
    orders = [(3, 250), (1, 40), (3, 15), (1, 60)]
    return [{"name": name, "total": sum(a for u, a in orders if u == i)} for i, name in users]


@task("small/first_error")
def _(read):
    return Tag("Error", "x7")


@task("small/transpose")
def _(read):
    return [list(r) for r in zip([1, 2, 3], [4, 5, 6])]


# ---------------------------------------------------------------- medium


def lines(text):
    return text.strip("\n").split("\n")


@task("medium/sales_csv")
def _(read):
    totals = collections.Counter()
    for line in lines(read("sales.csv"))[1:]:
        _, region, _, quantity, price = line.split(",")
        totals[region] += int(quantity) * int(price)
    assert len(set(totals.values())) == len(totals)
    return [{"region": region, "revenue": revenue} for region, revenue in totals.most_common()]


@task("medium/access_log")
def _(read):
    rows = [re.match(r'.*"\w+ (\S+) \S+" (\d+) (\d+)', line).groups() for line in lines(read("access.log"))]
    counts = collections.Counter(path for path, _, _ in rows)
    return {
        "requests": len(rows),
        "errors": sum(int(status) >= 400 for _, status, _ in rows),
        "bytes": sum(int(size) for _, _, size in rows),
        "busiest": min(counts, key=lambda path: (-counts[path], path)),
    }


@task("medium/inventory_json")
def _(read):
    items = json.loads(read("inventory.json"))["items"]
    active = [i for i in items if not i["discontinued"]]
    return {
        "value": sum(i["stock"] * i["price"] for i in active),
        "low": [i["sku"] for i in active if i["stock"] < 10],
        "fragile": sum("fragile" in i["tags"] for i in items),
    }


@task("medium/game_of_life")
def _(read):
    grid = [".......", "..#....", "...#...", ".###...", ".......", "......."]
    for _ in range(4):
        live = {(r, c) for r, row in enumerate(grid) for c, cell in enumerate(row) if cell == "#"}
        near = lambda r, c: sum((r + i, c + j) in live for i in (-1, 0, 1) for j in (-1, 0, 1) if i or j)
        grid = ["".join("#" if near(r, c) == 3 or (near(r, c) == 2 and (r, c) in live) else "." for c in range(7)) for r in range(6)]
    return grid


@task("medium/n_queens")
def _(read):
    import itertools

    return sum(len({p[i] + i for i in range(5)}) == len({p[i] - i for i in range(5)}) == 5 for p in itertools.permutations(range(5)))


@task("medium/shortest_path")
def _(read):
    edges = collections.defaultdict(list)
    for line in lines(read("graph.txt")):
        a, b, d = line.split()
        edges[a].append((b, int(d)))
        edges[b].append((a, int(d)))
    found, queue = [], [(0, ["A"])]
    while queue:
        distance, path = heapq.heappop(queue)
        if path[-1] == "G":
            found.append((distance, path))
            continue
        for node, d in edges[path[-1]]:
            if node not in path:
                heapq.heappush(queue, (distance + d, path + [node]))
    found.sort()
    assert found[0][0] < found[1][0]
    return {"distance": found[0][0], "path": found[0][1]}


@task("medium/knapsack")
def _(read):
    items = [(12, 24), (7, 13), (11, 23), (8, 15), (9, 16)]
    best = 0
    for mask in range(1 << len(items)):
        chosen = [item for i, item in enumerate(items) if mask >> i & 1]
        if sum(w for w, _ in chosen) <= 26:
            best = max(best, sum(v for _, v in chosen))
    return best


@task("medium/levenshtein")
def _(read):
    def distance(a, b):
        row = list(range(len(b) + 1))
        for i, x in enumerate(a, 1):
            previous, row = row, [i]
            for j, y in enumerate(b, 1):
                row.append(min(previous[j] + 1, row[-1] + 1, previous[j - 1] + (x != y)))
        return row[-1]

    return [distance(*pair) for pair in [("kitten", "sitting"), ("flaw", "lawn"), ("", "abc"), ("intention", "execution")]]


@task("medium/infix_calculator")
def _(read):
    return [int(eval(t)) for t in ["2 + 3 * 4", "(2 + 3) * 4", "100 - 20 - 5 * (6 - 2)", "2 * (3 + 4) - 18 / (1 + 2) / 2", "((7))"]]


@task("medium/rpn")
def _(read):
    def run(text):
        stack = []
        for token in text.split():
            if token.isdigit():
                stack.append(int(token))
                continue
            if len(stack) < 2:
                return Tag("Error", "stack")
            b, a = stack.pop(), stack.pop()
            if token == "/" and b == 0:
                return Tag("Error", "zero")
            stack.append({"+": a + b, "-": a - b, "*": a * b, "/": a // (b or 1)}[token])
        return Tag("Ok", stack[0]) if len(stack) == 1 else Tag("Error", "stack")

    return [run(t) for t in ["3 4 + 2 *", "5 1 2 + 4 * + 3 -", "1 +", "20 4 / 0 /", "1 2"]]


@task("medium/dependencies")
def _(read):
    needs = {line.split(":")[0]: set(line.split(":")[1].split()) for line in lines(read("tasks.txt"))}
    order = []
    while len(order) < len(needs):
        order.append(min(name for name in needs if name not in order and needs[name] <= set(order)))
    return order


@task("medium/maze")
def _(read):
    grid = lines(read("maze.txt"))
    cells = {(r, c): cell for r, row in enumerate(grid) for c, cell in enumerate(row) if cell != "#"}
    start = next(p for p, cell in cells.items() if cell == "S")
    seen, queue = {start: 0}, collections.deque([start])
    while queue:
        r, c = queue.popleft()
        if cells[r, c] == "E":
            return seen[r, c]
        for p in [(r + 1, c), (r - 1, c), (r, c + 1), (r, c - 1)]:
            if p in cells and p not in seen:
                seen[p] = seen[r, c] + 1
                queue.append(p)


@task("medium/bowling")
def _(read):
    def score(balls):
        total = i = 0
        for _ in range(10):
            if balls[i] == 10:
                total, i = total + sum(balls[i : i + 3]), i + 1
            elif balls[i] + balls[i + 1] == 10:
                total, i = total + sum(balls[i : i + 3]), i + 2
            else:
                total, i = total + balls[i] + balls[i + 1], i + 2
        return total

    return [score([10] * 12), score([9, 0] * 10), score([10, 7, 3, 9, 0, 10, 0, 8, 8, 2, 0, 6, 10, 10, 10, 8, 1])]


@task("medium/bank_ledger")
def _(read):
    accounts, rejected = {}, 0
    for line in lines(read("transactions.txt")):
        kind, *names, amount = line.split()
        amount = int(amount)
        if kind == "open":
            ok = names[0] not in accounts and amount >= 0
            if ok:
                accounts[names[0]] = amount
        else:
            ok = all(n in accounts for n in names) and amount >= 0
            if kind in ("withdraw", "transfer"):
                ok = ok and accounts[names[0]] >= amount
            if kind == "transfer":
                ok = ok and names[0] != names[1]
            if ok:
                accounts[names[0]] += amount if kind == "deposit" else -amount
                if kind == "transfer":
                    accounts[names[1]] += amount
        rejected += not ok
    return {"accounts": [{"name": n, "balance": b} for n, b in accounts.items()], "rejected": rejected}


@task("medium/file_tree")
def _(read):
    found = {}
    root = ROOT / "medium/file_tree/files/project"
    for path in root.rglob("*"):
        if path.is_file():
            files, size = found.get(path.suffix[1:] or "none", (0, 0))
            found[path.suffix[1:] or "none"] = (files + 1, size + path.stat().st_size)
    return [{"extension": e, "files": f, "bytes": b} for e, (f, b) in sorted(found.items())]


@task("medium/rewrite_config")
def _(read):
    return read("config.ini").replace("port = 8080", "port = 9090").replace("timeout = 30", "timeout = 60")


@task("medium/poker")
def _(read):
    def rank(hand):
        ranks = ["23456789TJQKA".index(card[0]) for card in hand.split()]
        counts = collections.Counter(ranks)
        order = sorted(counts, key=lambda r: (-counts[r], -r))
        shape = sorted(counts.values(), reverse=True)
        flush = len({card[1] for card in hand.split()}) == 1
        straight = len(counts) == 5 and max(ranks) - min(ranks) == 4
        kind = (
            8 if straight and flush else 7 if shape == [4, 1] else 6 if shape == [3, 2] else 5 if flush
            else 4 if straight else 3 if shape[0] == 3 else 2 if shape[:2] == [2, 2] else 1 if shape[0] == 2 else 0
        )
        return kind, order

    hands = [[rank(h) for h in line.split(" | ")] for line in lines(read("hands.txt"))]
    assert all(a != b for a, b in hands)
    return [1 if a > b else 2 for a, b in hands]


@task("medium/lru_cache")
def _(read):
    cache, hits = [], 0
    for key in read("requests.txt").split():
        hits += key in cache
        cache = ([key] + [k for k in cache if k != key])[:3]
    return {"hits": hits, "cache": cache}


@task("medium/text_wrap")
def _(read):
    import textwrap

    text = "EYG is a small language where every side effect is explicit and programs can be stored, hashed and moved between computers."
    return textwrap.wrap(text, 24, break_on_hyphens=False)


@task("medium/base64")
def _(read):
    import base64

    return [base64.b64encode(t.encode()).decode() for t in ["EYG", "Eat!", "greens", "", "naïve"]]


@task("medium/sudoku")
def _(read):
    found = []

    def solve(cells):
        if 0 not in cells:
            return found.append([cells[i : i + 4] for i in range(0, 16, 4)])
        at = cells.index(0)
        for n in range(1, 5):
            clash = any(cells[i] == n and (i // 4 == at // 4 or i % 4 == at % 4 or (i // 8 == at // 8 and i % 4 // 2 == at % 4 // 2)) for i in range(16))
            if not clash:
                solve(cells[:at] + [n] + cells[at + 1 :])

    solve([1, 0, 0, 0, 0, 0, 3, 0, 0, 1, 0, 0, 0, 0, 0, 2])
    assert len(found) == 1, found
    return found[0]


@task("medium/template")
def _(read):
    values = dict(line.split("=") for line in lines(read("values.txt")))
    return re.sub(r"\{\{(\w+)\}\}", lambda m: values.get(m[1], m[0]), read("letter.txt"))


@task("medium/diff")
def _(read):
    a, b = lines(read("old.txt")), lines(read("new.txt"))
    table = [[0] * (len(b) + 1) for _ in range(len(a) + 1)]
    for i, x in enumerate(a):
        for j, y in enumerate(b):
            table[i + 1][j + 1] = table[i][j] + 1 if x == y else max(table[i][j + 1], table[i + 1][j])
    kept = table[-1][-1]
    return {"kept": kept, "added": len(b) - kept, "removed": len(a) - kept}


@task("medium/big_factorial")
def _(read):
    return str(math.factorial(25))


@task("medium/parse_duration")
def _(read):
    def parse(text):
        match = re.fullmatch(r"(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?", text)
        if not match or not text:
            return Tag("Error")
        h, m, s = (int(g or 0) for g in match.groups())
        return Tag("Ok", h * 3600 + m * 60 + s)

    return [parse(t) for t in ["1h30m15s", "45m", "2h5s", "90", "5m1h", ""]]


@task("medium/state_machine")
def _(read):
    state, ignored = "Closed", 0
    for event in "open lock close lock open unlock open close open".split():
        after = {("open", "Closed"): "Open", ("close", "Open"): "Closed", ("lock", "Closed"): "Locked", ("unlock", "Locked"): "Closed"}.get((event, state))
        ignored += after is None
        state = after or state
    return {"state": Tag(state), "ignored": ignored}


# ---------------------------------------------------------------- large


def quotient(a, b):
    """Division rounded towards zero, Python rounds down."""
    return abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)


# The outcome of a function is its result for each item of inputs.eyg, which is written from here.
INPUTS = {}


def function(name, inputs):
    def decorate(f):
        INPUTS[name] = inputs
        ORACLES[name] = lambda read: [f(item) for item in inputs]
        return f

    return decorate


def example(path):
    """The file that the prompt shows is one of the inputs, the others are hidden."""
    return (ROOT / path).read_text()


@function(
    "large/stack_vm",
    [
        example("large/stack_vm/files/program.asm"),
        "HALT",
        "PUSH 2\nPUSH 7 ; top\nSUB\nDUP\nPRINT\nPUSH -7\nPUSH 2\nDIV\nPRINT\nPUSH -7\nPUSH -2\nMOD\nHALT\n",
        "  JMP end\n\nagain:\n  PRINT\nend: ; two labels\nlast:\n  LOAD n\n  PUSH 1\n  ADD\n  DUP\n  STORE n\n  PUSH 4\n  EQ\n  JZ last\n  LOAD n\n  HALT",
        "PUSH 3\nCALL down\nPUSH 100\nHALT\ndown:\nDUP\nPRINT\nPUSH 1\nSUB\nDUP\nJZ stop\nCALL down\nstop:\nDUP\nNOT\nPRINT\nRET\n",
    ],
)
def _(text):
    code, labels = [], {}
    for line in text.splitlines():
        line = line.split(";")[0].strip()
        if line.endswith(":"):
            labels[line[:-1]] = len(code)
        elif line:
            code.append(line.split())
    stack, calls, names, output, at, steps = [], [], collections.Counter(), [], 0, 0
    binary = {
        "ADD": lambda b, a: b + a,
        "SUB": lambda b, a: b - a,
        "MUL": lambda b, a: b * a,
        "DIV": quotient,
        "MOD": lambda b, a: b - a * quotient(b, a),
        "EQ": lambda b, a: int(b == a),
        "LT": lambda b, a: int(b < a),
    }
    while True:
        name, *argument = code[at]
        at, steps = at + 1, steps + 1
        match name:
            case "PUSH":
                stack.append(int(argument[0]))
            case "POP":
                stack.pop()
            case "DUP":
                stack.append(stack[-1])
            case "SWAP":
                stack[-2:] = [stack[-1], stack[-2]]
            case "OVER":
                stack.append(stack[-2])
            case "NOT":
                stack.append(int(stack.pop() == 0))
            case "LOAD":
                stack.append(names[argument[0]])
            case "STORE":
                names[argument[0]] = stack.pop()
            case "JMP":
                at = labels[argument[0]]
            case "JZ":
                at = labels[argument[0]] if stack.pop() == 0 else at
            case "CALL":
                calls.append(at)
                at = labels[argument[0]]
            case "RET":
                at = calls.pop()
            case "PRINT":
                output.append(stack.pop())
            case "HALT":
                return {"output": output, "steps": steps, "stack": stack[::-1]}
            case _:
                a = stack.pop()
                stack.append(binary[name](stack.pop(), a))


@function(
    "large/tiny_language",
    [
        example("large/tiny_language/files/program.tiny"),
        "",
        "print 1;# the end",
        "a=5;b=a*-2;print(a+b)*3;print a-b-1;print a/b;print b%3;print 7/-2;",
        "x = 3; while (x) { print x; x = x - 1; if (x == 1) { y = x; } } print y; print zero;",
        "if (1 > 2) { print 1 / 0; } else { if (2 > 1) { ok = 1; } else { ok = 2; } } print ok; while (ok < 1) { bad = 1; }",
        "n = 20; i = 0; a = 0; b = 1; while (i != n) { t = a + b; a = b; b = t; i = i + 1; } print a;",
        "print 2 * (3 + 4) * 5 % 9; print -(2 + 3) * 2; print 10 - 4 / 2 > 7; print 3 == 3 ; print 3 != 3;\n# nothing\n",
    ],
)
def _(text):
    source = re.sub("#.*", "", text)
    tokens = re.findall(r"[a-z]+|\d+|==|!=|[-+*/%<>=;(){}]", source) + [None]
    names, output = {}, []
    at = 0

    def take(expected=None):
        nonlocal at
        token = tokens[at]
        assert expected in (None, token), (expected, token)
        at += 1
        return token

    def left(operand, operators):
        value = operand()
        while tokens[at] in operators:
            value = operators[take()](value, operand())
        return value

    def expression():
        value = add()
        compare = {"<": int.__lt__, ">": int.__gt__, "==": int.__eq__, "!=": int.__ne__}
        return int(compare[take()](value, add())) if tokens[at] in compare else value

    def add():
        return left(multiply, {"+": int.__add__, "-": int.__sub__})

    def multiply():
        # Code that is skipped can divide by 0.
        safe = lambda f: lambda a, b: f(a, b) if b else 0
        operators = {"*": int.__mul__, "/": safe(quotient), "%": safe(lambda a, b: a - b * quotient(a, b))}
        return left(unary, operators)

    def unary():
        token = take()
        if token == "-":
            return -unary()
        if token == "(":
            value = expression()
            take(")")
            return value
        return int(token) if token.isdigit() else names.get(token, 0)

    def condition():
        take("(")
        value = expression()
        take(")")
        return value != 0

    def block(live):
        take("{")
        while tokens[at] != "}":
            statement(live)
        take("}")

    def statement(live):
        nonlocal at
        match take():
            case "print":
                value = expression()
                take(";")
                if live:
                    output.append(value)
            case "if":
                holds = condition()
                block(live and holds)
                if tokens[at] == "else":
                    take()
                    block(live and not holds)
            case "while":
                start = at
                while True:
                    at = start
                    holds = condition() and live
                    block(holds)
                    if not holds:
                        break
            case name:
                take("=")
                value = expression()
                take(";")
                if live:
                    names[name] = value

    while tokens[at]:
        statement(True)
    return {"output": output, "variables": [{"name": n, "value": v} for n, v in sorted(names.items())]}


@function(
    "large/spreadsheet",
    [
        example("large/spreadsheet/files/sheet.txt"),
        "A1 = 7\n",
        "B1 = A1 * A2\nA1 = 3 - 1 - 1\nA2 = ( A1 + 4 ) * ( 2 - 5 )\n\nC9 = SUM(A1:B2) - -4\n",
        "A1 = B1\nB1 = C1\nC1 = A1\nD1 = COUNT(A1:C1)\nE1 = D1 + MAX(A1:A1)\nF1 = 1 / 0 + G1\nG1 = Z1 / 0\n",
        "A10 = 5\nA2 = A10 * 3\nA1 = MIN(A1:A10)\nB1 = MIN(A2:A10) + SUM(A3:A9)\nB2 = -20 / 3 * 3\n",
    ],
)
def _(text):
    cells = dict(line.split(" = ", 1) for line in text.splitlines() if line)

    class Fail(Exception):
        pass

    def compute(cell, seen):
        """The value of the cell, a cell already being computed is in a cycle."""
        if cell not in cells:
            raise Fail("Missing")
        if cell in seen:
            raise Fail("Cycle")
        tokens = re.findall(r"[A-Z]+\d+|[A-Z]+|\d+|[-+*/():]", cells[cell]) + [None]
        seen = seen | {cell}

        def left(operand, operators):
            value = operand()
            while tokens[0] in operators:
                operator = tokens.pop(0)
                value = operators[operator](value, operand())
            return value

        def divide(a, b):
            if b == 0:
                raise Fail("Divide")
            return quotient(a, b)

        def expression():
            return left(product, {"+": int.__add__, "-": int.__sub__})

        def product():
            return left(atom, {"*": int.__mul__, "/": divide})

        def atom():
            token = tokens.pop(0)
            if token == "-":
                return -int(tokens.pop(0))
            if token == "(":
                value = expression()
                assert tokens.pop(0) == ")"
                return value
            if token.isdigit():
                return int(token)
            if token in ("SUM", "MIN", "MAX", "COUNT"):
                _, first, _, last, _ = [tokens.pop(0) for _ in range(5)]
                within = [
                    f"{column}{row}"
                    for row in range(int(first[1:]), int(last[1:]) + 1)
                    for column in map(chr, range(ord(first[0]), ord(last[0]) + 1))
                    if f"{column}{row}" in cells
                ]
                if token == "COUNT":
                    return len(within)
                return {"SUM": sum, "MIN": min, "MAX": max}[token](compute(c, seen) for c in within)
            return compute(token, seen)

        return expression()

    def outcome(cell):
        try:
            return Tag("Ok", compute(cell, frozenset()))
        except Fail as reason:
            return Tag("Error", Tag(str(reason)))

    return [{"cell": cell, "value": outcome(cell)} for cell in cells]


@task("large/query_engine")
def _(read):
    def table(name):
        header, *lines = [line.split(",") for line in read(f"{name}.csv").splitlines()]
        return [{**dict(zip(header, line)), **{f"{name}.{k}": v for k, v in zip(header, line)}} for line in lines]

    whole = re.compile(r"-?\d+$")
    pattern = re.compile(
        r"SELECT (?P<items>.+?) FROM (?P<table>\w+)(?: JOIN (?P<join>\w+) ON (?P<a>\S+) = (?P<b>\S+))?"
        r"(?: WHERE (?P<where>.+?))?(?: GROUP BY (?P<group>\S+))?"
        r"(?: ORDER BY (?P<order>\S+)(?P<desc> DESC)?)?(?: LIMIT (?P<limit>\d+))?$"
    )

    def holds(row, condition):
        column, operator, value = condition.split(" ", 2)
        got = row[column]
        if value.startswith("'"):
            value = value[1:-1]
        else:
            got, value = int(got), int(value)
        return {"=": got == value, "!=": got != value, "<": got < value, ">": got > value}[operator] if not isinstance(value, str) else (got == value) == (operator == "=")

    def compute(item, rows):
        if item == "COUNT(*)":
            return str(len(rows))
        function, column = re.fullmatch(r"(?:(SUM|MIN|MAX)\()?([\w.]+)\)?", item).groups()
        if function is None:
            return rows[0][column]
        return str({"SUM": sum, "MIN": min, "MAX": max}[function](int(row[column]) for row in rows))

    def run(query):
        q = pattern.match(query).groupdict()
        rows = table(q["table"])
        if q["join"]:
            pairs = [{**a, **b} for a in rows for b in table(q["join"])]
            rows = [row for row in pairs if row[q["a"]] == row[q["b"]]]
        for condition in (q["where"] or "").split(" AND ") if q["where"] else []:
            rows = [row for row in rows if holds(row, condition)]
        items = re.split(r"\s*,\s*", q["items"])
        if q["group"]:
            groups = {}
            for row in rows:
                groups.setdefault(row[q["group"]], []).append(row)
            groups = list(groups.values())
        elif any("(" in item for item in items):
            groups = [rows]
        else:
            groups = [[row] for row in rows]
        result = [[compute(item, group) for item in items] for group in groups]
        if q["order"]:
            at = items.index(q["order"])
            numeric = all(whole.match(row[at]) for row in result)
            result.sort(key=lambda row: int(row[at]) if numeric else row[at].encode(), reverse=bool(q["desc"]))
        return result[: int(q["limit"])] if q["limit"] else result

    return [run(query) for query in read("queries.sql").splitlines()]


@task("large/warehouse")
def _(read):
    batches, orders, spent, paid = [], {}, collections.Counter(), collections.Counter()
    revenue = costs = mistakes = today = 0

    def ship(order):
        nonlocal revenue, costs
        usable = [b for b in batches if b["sku"] == order["sku"] and b["expires"] >= today and b["left"]]
        for batch in sorted(usable, key=lambda b: b["expires"]):
            count = min(batch["left"], order["waiting"])
            batch["left"] -= count
            order["waiting"] -= count
            order["shipped"] += count
            revenue += count * order["price"]
            costs += count * batch["cost"]
            spent[order["customer"]] += count * order["price"]
            paid[order["customer"]] += count * order["price"]

    for line in read("events.txt").splitlines():
        kind, day, *rest = line.split(" ")
        today = int(day)
        if kind == "RECEIVE":
            sku, quantity, cost, expires = rest
            batches.append({"sku": sku, "left": int(quantity), "cost": int(cost), "expires": int(expires)})
            for order in orders.values():
                if order["sku"] == sku and order["waiting"]:
                    ship(order)
        elif kind == "ORDER":
            name, customer, sku, quantity, price = rest
            price = int(price) * 90 // 100 if paid[customer] >= 100000 else int(price)
            spent[customer] += 0
            orders[name] = {"customer": customer, "sku": sku, "waiting": int(quantity), "shipped": 0, "price": price}
            ship(orders[name])
        elif kind == "CANCEL":
            orders[rest[0]]["waiting"] = 0
        elif kind == "RETURN":
            order, quantity = orders[rest[0]], int(rest[1])
            if quantity > order["shipped"]:
                mistakes += 1
                continue
            order["shipped"] -= quantity
            revenue -= quantity * order["price"]
            spent[order["customer"]] -= quantity * order["price"]
    stock = {batch["sku"]: 0 for batch in sorted(batches, key=lambda b: b["sku"])}
    for batch in batches:
        if batch["expires"] >= today:
            stock[batch["sku"]] += batch["left"]
    return {
        "revenue": revenue,
        "margin": revenue - costs,
        "waste": sum(b["left"] * b["cost"] for b in batches if b["expires"] < today),
        "waiting": [{"order": name, "quantity": o["waiting"]} for name, o in orders.items() if o["waiting"]],
        "stock": [{"sku": sku, "quantity": quantity} for sku, quantity in stock.items()],
        "customers": [{"customer": c, "spent": s} for c, s in sorted(spent.items(), key=lambda item: (-item[1], item[0]))],
        "mistakes": mistakes,
    }


# One program with the work of many others, its prompt and files are written from theirs.
OMNIBUS = {
    "large/omnibus_small": [
        "small/caesar", "small/balanced_brackets", "small/collatz", "small/count_primes", "small/csv_line",
        "small/day_of_week", "small/from_roman", "small/to_roman", "small/hexadecimal", "small/inner_join",
        "small/integer_sqrt", "small/look_and_say", "small/luhn", "small/matrix_multiply", "small/max_subarray",
        "small/mod_pow", "small/pascal_row", "small/popcount", "small/run_length", "small/spiral",
        "small/title_case", "small/transpose", "small/triangles", "small/word_frequency",
    ],
    "large/omnibus_medium": [
        "medium/access_log", "medium/bowling", "medium/dependencies", "medium/game_of_life",
        "medium/infix_calculator", "medium/knapsack", "medium/levenshtein", "medium/maze",
        "medium/parse_duration", "medium/poker", "medium/rpn", "medium/sales_csv", "medium/shortest_path",
        "medium/template", "medium/text_wrap",
    ],
}


def omnibus(name):
    def compute(_read):
        def answer(part):
            return ORACLES[part](lambda path: (ROOT / part / "files" / path).read_text())

        return {part.split("/")[1]: answer(part) for part in OMNIBUS[name]}

    return compute


for name in OMNIBUS:
    ORACLES[name] = omnibus(name)


def omnibus_files(name):
    parts = OMNIBUS[name]
    fields = ", ".join(part.split("/")[1] for part in parts)
    intro = (
        f"This is {len(parts)} separate problems. Solve them all in one program that returns a record with the "
        f"result of each, the fields are `{{{fields}}}`. Where a problem says to return a value, that is the value of its field."
    )
    prompts = [f"## {part.split('/')[1]}\n\n{(ROOT / part / 'prompt.md').read_text().strip()}" for part in parts]
    files = {ROOT / name / "prompt.md": "\n\n".join([intro, *prompts]) + "\n"}
    for part in parts:
        for path in (ROOT / part / "files").rglob("*"):
            if path.is_file():
                files[ROOT / name / "files" / path.relative_to(ROOT / part / "files")] = path.read_text()
    return files


# ---------------------------------------------------------------- function

@function("function/slug", ["", "a", "--", "Hello, World!", "  Spaces  everywhere ", "already-a-slug", "UPPER_case 99%", "tabs\tand\nlines", "é accent", "x!!!y???z", "2026", "!a", "a!"])
def _(title):
    return re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")


def intervals(*pairs):
    return [{"from": a, "to": b} for a, b in pairs]


@function("function/merge_intervals", [
    intervals(),
    intervals((1, 2)),
    intervals((1, 3), (3, 5)),
    intervals((1, 3), (4, 5)),
    intervals((4, 5), (1, 3)),
    intervals((1, 10), (2, 3), (4, 5)),
    intervals((8, 9), (1, 2), (2, 8)),
    intervals((-5, -1), (-3, 0), (7, 7), (7, 7)),
    intervals((10, 12), (5, 6), (1, 2), (6, 9)),
])
def _(items):
    merged = []
    for a, b in sorted((item["from"], item["to"]) for item in items):
        if merged and a <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    return intervals(*merged)


@function("function/roman", [1, 3, 4, 9, 14, 40, 90, 399, 944, 1994, 2026, 3888, 3999, 4000, 0, -5])
def _(n):
    if not 1 <= n <= 3999:
        return Tag("Error")
    pairs = ["I V X", "X L C", "C D M", "M . ."]
    shapes = ["", "a", "aa", "aaa", "ab", "b", "ba", "baa", "baaa", "ac"]
    text = ""
    for place in range(3, -1, -1):
        one, five, ten = pairs[place].split()
        shape = shapes[n // 10**place % 10]
        text += shape.replace("a", one).replace("b", five).replace("c", ten)
    return Tag("Ok", text)


# ---------------------------------------------------------------- api

DNSIMPLE = json.loads((ROOT.parent / "worlds/dnsimple.json").read_text())


def host(zone, record):
    return f"{record['name']}.{zone['name']}".lstrip(".")


def zones_by_name():
    return sorted(DNSIMPLE["zones"], key=lambda zone: zone["name"])


def server_records(change):
    """The records the server holds after changing its zones."""
    zones = json.loads(json.dumps(DNSIMPLE["zones"]))
    writes = change(zones)
    return {"writes": writes, "records": [world_record(r) for zone in zones for r in zone["records"]]}


def world_record(record):
    return {**record, "priority": Tag("None") if record["priority"] is None else Tag("Some", record["priority"])}


@task("api/short_ttl")
def _(read):
    hosts = [host(z, r) for z in zones_by_name() for r in z["records"] if r["type"] == "A" and r["ttl"] < 600]
    return {"count": len(hosts), "hosts": hosts}


@task("api/move_server")
def _(read):
    def change(zones):
        old = [r for z in zones for r in z["records"] if r["type"] == "A" and r["content"] == "203.0.113.10"]
        for record in old:
            record.update(content="198.51.100.7", ttl=300)
        return len(old)

    world = server_records(change)
    return {"value": world["writes"], "world": world}


@task("api/add_dmarc")
def _(read):
    created = []

    def change(zones):
        for zone in sorted(zones, key=lambda zone: zone["name"]):
            if not any(r["name"] == "_dmarc" and r["type"] == "TXT" for r in zone["records"]):
                record = {"id": 9001 + len(created), "name": "_dmarc", "content": f"v=DMARC1; p=none; rua=mailto:postmaster@{zone['name']}", "ttl": 3600, "priority": None, "type": "TXT", "system_record": False}
                zone["records"].append(record)
                created.append({"zone": zone["name"], "id": record["id"]})
        return len(created)

    world = server_records(change)
    return {"value": created, "world": world}


@task("agent/expiring_domains")
def _(read):
    found = [d for d in DNSIMPLE["domains"] if not d["auto_renew"] and d["expires_at"] < "2026-07-01"]
    found.sort(key=lambda d: d["expires_at"])
    assert len({d["expires_at"] for d in found}) == len(found)
    return [{"domain": d["name"], "renewal": round(float(d["renewal_price"]) * 100)} for d in found]


def world_data():
    """The data of the mock server as EYG source."""
    zones = [{**z, "records": [world_record(r) for r in z["records"]]} for z in DNSIMPLE["zones"]]
    return "// Written by oracle.py from dnsimple.json\n" + eyg({"zones": zones, "domains": DNSIMPLE["domains"]}) + "\n"


def main():
    check = "--check" in sys.argv
    files = {}
    for name in OMNIBUS:
        files.update(omnibus_files(name))
    if not check:
        for path, text in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
    found = {f"{p.parent.parent.name}/{p.parent.name}" for p in ROOT.glob("*/*/prompt.md")}
    problems = [f"no oracle for {name}" for name in sorted(found - set(ORACLES))]
    problems += [f"no prompt for {name}" for name in sorted(set(ORACLES) - found)]
    files[ROOT.parent / "worlds/dnsimple_data.eyg"] = world_data()
    for name, oracle in ORACLES.items():
        answer = oracle(lambda path: (ROOT / name / "files" / path).read_text())
        files[ROOT / name / "expected.eyg"] = eyg(answer) + "\n"
    for name, inputs in INPUTS.items():
        files[ROOT / name / "inputs.eyg"] = eyg(inputs) + "\n"
    for path, text in files.items():
        if not check:
            path.write_text(text)
        elif not path.exists() or path.read_text() != text:
            problems.append(f"{path.relative_to(ROOT.parent)} is not {text.strip()[:200]}")
    print("\n".join(problems) or f"{len(ORACLES)} answers agree")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
