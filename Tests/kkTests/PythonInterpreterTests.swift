import XCTest
@testable import kk

final class PythonInterpreterTests: XCTestCase {
    private func run(_ code: String, runtime: PythonRuntime = PythonRuntime()) -> PythonExecutionResult {
        runtime.execute(code)
    }

    func testBigIntArithmeticFloorDivModuloPowAndBitwise() {
        let res = run("""
        a = 2 ** 100
        b = pow(3, 1000, 97)
        c = (-7 // 2, -7 % 2)
        d = (~5, -16 >> 2, 1 << 64)
        (a, b, c, d)
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.result, "(1267650600228229401496703205376, 36, (-4, 1), (-6, -4, 18446744073709551616))")
    }

    func testControlFlowComprehensionsClosuresClassesAndGenerators() {
        let res = run("""
        def make_adder(k):
            return lambda x: x + k

        add5 = make_adder(5)
        squares = [x * x for x in range(1, 6) if x % 2 == 1]
        mapping = {k: v for k, v in zip(['a', 'b', 'c'], [10, 20, 30])}

        class Vector:
            def __init__(self, x, y):
                self.x = x
                self.y = y
            def __add__(self, other):
                return Vector(self.x + other.x, self.y + other.y)
            def __repr__(self):
                return f"Vector({self.x}, {self.y})"

        def evens(n):
            for i in range(n):
                if i % 2 == 0:
                    yield i

        v = Vector(1, 2) + Vector(3, 4)
        first, *mid, last = [10, 20, 30, 40, 50]
        print(f"v={v}, sum={add5(10):.1f}")
        (squares, mapping['b'], list(evens(7)), first, mid, last)
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.stdout, "v=Vector(4, 6), sum=15.0\n")
        XCTAssertEqual(res.result, "([1, 9, 25], 20, [0, 2, 4, 6], 10, [20, 30, 40], 50)")
    }

    func testExceptionsTryExceptElseFinallyAndContextManagers() {
        let res = run("""
        log = []
        class Ctx:
            def __enter__(self):
                log.append('enter')
                return 42
            def __exit__(self, exc_type, exc, tb):
                log.append('exit')
                return False

        with Ctx() as val:
            log.append(val)

        try:
            x = 1 / 0
        except ZeroDivisionError as e:
            log.append('caught')
        finally:
            log.append('finally')

        log
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.result, "['enter', 42, 'exit', 'caught', 'finally']")
    }

    func testMathCMathStatisticsRandomFractionsDecimal() {
        let res = run("""
        import math, cmath, statistics, random
        from fractions import Fraction
        from decimal import Decimal

        random.seed(42)
        picks = [random.randint(1, 100) for _ in range(4)]
        random.seed(42)
        picks_repeat = [random.randint(1, 100) for _ in range(4)]
        assert picks == picks_repeat

        data = [2, 4, 4, 4, 5, 5, 7, 9]
        reg = statistics.linear_regression([1, 2, 3, 4], [3, 5, 7, 9])
        f_sum = Fraction(1, 3) + Fraction(1, 6)
        d_sum = Decimal('0.1') + Decimal('0.2')
        z = cmath.sqrt(-4)

        (
            math.comb(10, 3),
            math.factorial(10),
            math.gcd(48, 18),
            math.lcm(12, 18),
            round(statistics.mean(data), 2),
            round(statistics.pstdev(data), 4),
            (round(reg.slope, 4), round(reg.intercept, 4)),
            str(f_sum),
            str(d_sum),
            round(z.imag, 4)
        )
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.result, "(120, 3628800, 6, 36, 5.0, 2.0, (2.0, 1.0), '1/2', '0.3', 2.0)")
    }

    func testCollectionsItertoolsFunctoolsHeapqBisectOperator() {
        let res = run("""
        from collections import Counter, defaultdict, deque, namedtuple, OrderedDict
        import itertools, functools, heapq, bisect, operator

        c = Counter("abracadabra")
        dd = defaultdict(list)
        for k, v in [('x', 1), ('y', 2), ('x', 3)]:
            dd[k].append(v)
        dq = deque([1, 2, 3], maxlen=3)
        dq.append(4)
        Point = namedtuple('Point', ['x', 'y'])
        p = Point(3, 4)

        combos = list(itertools.combinations([1, 2, 3, 4], 2))
        lazy_hit = next(x for x in itertools.count(10) if x % 7 == 0)
        prod = functools.reduce(operator.mul, [1, 2, 3, 4, 5])

        @functools.lru_cache(maxsize=None)
        def fib(n):
            return n if n < 2 else fib(n - 1) + fib(n - 2)

        h = [5, 1, 9, 3]
        heapq.heapify(h)
        smallest = heapq.heappop(h)

        arr = [10, 20, 30, 40]
        pos = bisect.bisect_left(arr, 25)

        (c.most_common(2), dd['x'], list(dq), p.x + p.y, len(combos), lazy_hit, prod, fib(30), smallest, pos)
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.result, "([('a', 5), ('b', 2)], [1, 3], [2, 3, 4], 7, 6, 14, 120, 832040, 1, 2)")
    }

    func testTimeDatetimeJSONRegexCSVBase64HashlibUrllib() {
        let res = run("""
        import time, datetime, json, re, csv, io, base64, hashlib, urllib.parse

        t = time.time()
        assert t > 1_000_000_000
        d1 = datetime.date(2026, 1, 1)
        d2 = d1 + datetime.timedelta(days=31)

        parsed = json.loads('{"scores": [10, 20, 30], "ok": true}')
        nums = re.findall(r'\\d+', 'Order #42 costs $199')
        cleaned = re.sub(r'\\s+', '-', 'a   b\\tc')

        rows = list(csv.DictReader(io.StringIO("name,val\\nfoo,1\\nbar,2")))
        b64 = base64.b64encode(b"kk").decode()
        sha = hashlib.sha256(b"hello").hexdigest()[:8]
        u = urllib.parse.urlparse("https://example.com/path?a=1&b=2")

        (d2.isoformat(), sum(parsed['scores']), nums, cleaned, rows[1]['name'], b64, sha, u.netloc)
        """)
        XCTAssertNil(res.error)
        XCTAssertEqual(res.result, "('2026-02-01', 60, ['42', '199'], 'a-b-c', 'bar', 'a2s=', '2cf24dba', 'example.com')")
    }

    func testPersistentSessionAcrossTurnsAndReset() async {
        let session = PythonSession()
        let first = await session.execute("data = [10, 20, 30, 40]\nmean = sum(data) / len(data)")
        XCTAssertNil(first.error)

        let second = await session.execute("mean * 2")
        XCTAssertNil(second.error)
        XCTAssertEqual(second.result, "50.0")

        let afterReset = await session.execute("mean", reset: true)
        XCTAssertNotNil(afterReset.error)
        XCTAssertTrue(afterReset.error?.contains("NameError") == true)
    }

    func testSandboxGuardsBlockInfiniteLoopsDeepRecursionAndFileIO() {
        let infLoop = PythonRuntime(maxSteps: 5_000).execute("while True:\n    pass")
        XCTAssertNotNil(infLoop.error)
        XCTAssertTrue(infLoop.error?.contains("step limit") == true)

        let rec = run("def f(): return f()\nf()")
        XCTAssertNotNil(rec.error)
        XCTAssertTrue(rec.error?.contains("RecursionError") == true)

        let fileIO = run("open('/etc/passwd')")
        XCTAssertNotNil(fileIO.error)
        XCTAssertTrue(fileIO.error?.contains("PermissionError") == true)
    }

    /// Model-written code must surface Python errors, never crash the host app.
    func testHostileInputsRaisePythonErrorsInsteadOfCrashing() {
        let cases: [(String, String)] = [
            ("import re\nre.search('foo')", "TypeError"),
            ("import statistics\nstatistics.median()", "TypeError"),
            ("import re\nre.search('a', 'a').start(99)", "IndexError"),
            ("[1, 2, 3].index(1, 5, 2)", "ValueError"),
            ("'ab' * (2**62)", "MemoryError"),
            ("import random\nrandom.randint(-2**62, 2**62)", "OverflowError"),
            ("import datetime\ndatetime.timedelta(seconds=1e300)", "OverflowError"),
            ("x = 1 << 65000\nx * x", "OverflowError"),
            ("pow(2, 1 << 65000, (1 << 65000) - 1)", "OverflowError"),
            ("s = 'a' * 1000000\nfor _ in range(12):\n    s = s + s", "MemoryError"),
            ("'a'.ljust(10**12)", "MemoryError"),
            ("f'{1:999999999999}'", "ValueError"),
            ("import random\nrandom.choices([1], k=10**9)", "MemoryError"),
            ("import decimal\ndecimal.Decimal(float('inf'))", "ValueError"),
            ("import itertools\nitertools.combinations_with_replacement('abc', 2**62)", "MemoryError"),
            ("import json\na = []\na.append(a)\njson.dumps(a)", "ValueError"),
            ("a = []\na.append(a)\nb = []\nb.append(b)\na == b", "RecursionError"),
            ("import re\nre.search('(a+)+$', 'a' * 35 + '!')", "TimeoutError"),
            ("import json\njson.dumps([1 << 2000])", "OverflowError"),
            ("1 << (2**63 - 1)", "OverflowError"),
            ("import fractions\nfractions.Fraction.__neg__('x')", "TypeError"),
            ("import functools\nfunctools.lru_cache()()", "TypeError"),
            ("import dataclasses\ndataclasses.dataclass()()", "TypeError"),
            ("s = 'a' + chr(769) * 100000\ns * 1000000", "MemoryError"),
            ("import re\nre.sub('.', 'a' * 100000, 'x' * 100000)", "MemoryError"),
            ("a = [1, 2]\na[::0] = []", "ValueError"),
        ]
        for (code, expected) in cases {
            let res = run(code)
            XCTAssertTrue(res.error?.contains(expected) == true, "\(code) -> \(String(describing: res.error))")
        }
    }

    func testRecursiveAndDeeplyNestedValues() {
        XCTAssertEqual(run("a = []\na.append(a)\na").result, "[[...]]")
        XCTAssertEqual(run("d = {}\nd['self'] = d\nd").result, "{'self': {...}}")
        XCTAssertEqual(run("a = []\na.append(a)\na == a").result, "True")
        // Freeing a long chain must not recurse through deinit and overflow the stack.
        let chain = run("a = []\nfor i in range(100000):\n    a = [a]\na = None\n'ok'")
        XCTAssertEqual(chain.result, "'ok'", String(describing: chain.error))
        XCTAssertEqual(run("a = [1, 2, 3]\na[2:1] = [9]\na").result, "[1, 2, 9, 3]")
        XCTAssertEqual(run("len(range(-2**63, 2**63 - 1))").result, "9223372036854775807")
        XCTAssertEqual(run("'abc'.replace('', '-')").result, "'-a-b-c-'")
        XCTAssertEqual(run("range(10**12)[:1]").result, "range(0, 1)")
        XCTAssertEqual(run("next(reversed(range(10**12)))").result, "999999999999")
        XCTAssertEqual(run("import bisect\na = [1, 2]\nbisect.insort(a, 0, 10)\na").result, "[1, 2, 0]")
        XCTAssertEqual(run("import io\ns = io.StringIO('ab')\ns.read(1)\ns.read(2**63 - 1)").result, "'b'")
        XCTAssertNil(run("a = [1]\nfor _ in range(30):\n    a = [a, a]\nlen(repr(a))").error)
    }

    func testWithStatementDoesNotSwallowReturn() {
        let res = run("""
        class C:
            def __enter__(self): return self
            def __exit__(self, *a): return True
        def f():
            with C():
                return 42
            return 0
        f()
        """)
        XCTAssertEqual(res.result, "42")
    }

    func testSleepHonorsDeadlineAndSessionSurvivesTimeouts() async {
        let start = Date()
        let res = PythonRuntime(timeout: 1).execute("import time\nfor _ in range(200):\n    time.sleep(1)")
        XCTAssertTrue(res.error?.contains("TimeoutError") == true, String(describing: res.error))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)

        let session = PythonSession(timeout: 1)
        _ = await session.execute("keep = 7")
        let slow = await session.execute("while True:\n    pass")
        XCTAssertNotNil(slow.error) // step limit or timeout, whichever comes first
        let after = await session.execute("keep")
        XCTAssertEqual(after.result, "7")
    }

    func testSleepMatchesWallClockDurationAndHandlesEdgeCases() {
        let hostStart = Date()
        let res = PythonRuntime(timeout: 5).execute("""
        import time
        t0 = time.time()
        m0 = time.monotonic()
        time.sleep(1.5)
        (round(time.time() - t0, 3), round(time.monotonic() - m0, 3))
        """)
        let hostElapsed = Date().timeIntervalSince(hostStart)
        XCTAssertNil(res.error, String(describing: res.error))
        XCTAssertGreaterThanOrEqual(hostElapsed, 1.45)
        XCTAssertLessThan(hostElapsed, 2.3)

        let parsed = res.result?
            .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? []
        XCTAssertEqual(parsed.count, 2, "Unexpected result: \(String(describing: res.result))")
        if parsed.count == 2 {
            XCTAssertGreaterThanOrEqual(parsed[0], 1.45)
            XCTAssertLessThan(parsed[0], 2.3)
            XCTAssertGreaterThanOrEqual(parsed[1], 1.45)
            XCTAssertLessThan(parsed[1], 2.3)
        }

        XCTAssertNil(run("import time\ntime.sleep(0)").error)
        XCTAssertTrue(run("import time\ntime.sleep(-0.5)").error?.contains("ValueError") == true)
        XCTAssertTrue(run("import time\ntime.sleep(float('nan'))").error?.contains("ValueError") == true)

        let infStart = Date()
        let infRes = PythonRuntime(timeout: 0.3).execute("import time\ntime.sleep(float('inf'))")
        XCTAssertTrue(infRes.error?.contains("TimeoutError") == true, String(describing: infRes.error))
        XCTAssertLessThan(Date().timeIntervalSince(infStart), 1.5)
    }
}
