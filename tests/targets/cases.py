#!/usr/bin/env python3
"""The table of cases for the primitives of src/prims.scm and src/low.scm: what each must give where it matters. README.md is the manual.

    cases.py [property ...] --program FILE     write the program that runs the cases: harness.scm, and calls of it
    cases.py [property ...] --check FILE       compare what it has printed with the table; status 1 if it is not the same
    cases.py --arrived FILE                    FILE is the program as `tower --to segments' prints it: does each operation of the table still occur there?
    cases.py --forgotten                       is there a primitive that the table neither has nor excuses?

Properties of the target, see src/target.scm: fixnum-bits=61, words=yes. The answers are computed here, with Python's exact integers and with
doubles of the machine, from docs/LANGUAGE.md, docs/LOWLEVEL.md and src/checks.scm; never from what a back end prints."""
import math, os, re, struct, sys

here = os.path.dirname(os.path.abspath(__file__))
properties = {"fixnum-bits": "61", "words": "yes"}
for a in sys.argv[1:]:
    if "=" in a:
        name, value = a.split("=")
        if name not in properties: sys.exit("cases.py: no such property: " + name)
        properties[name] = value
BITS, WORDS = int(properties["fixnum-bits"]), properties["words"] == "yes"
MOST, LEAST = 2 ** (BITS - 1) - 1, -2 ** (BITS - 1)
inf, nan = math.inf, math.nan

# ---- Values. Python's int, float and bool are fixnums, flonums and booleans; these are the others.

class Value:
    def __init__(self, tag, *parts): self.tag, self.parts = tag, parts
    def __eq__(self, other): return isinstance(other, Value) and (self.tag, self.parts) == (other.tag, other.parts)
def symbol(name): return Value("symbol", name)
def string(text): return Value("string", *text)
def char(n): return Value("char", n)
def vector(*l): return Value("vector", *l)
def doubles(*l): return Value("doubles", *l)
def pair(a, b): return Value("pair", a, b)
null, void, eof, procedure = Value("null"), Value("void"), Value("eof"), Value("procedure")
def bignum(n):                          # digits in base 2^60
    digits, m = [], abs(n)
    while m: digits.append(m % 2 ** 60); m //= 2 ** 60
    return Value("bignum", n, *digits)
x, abc = symbol("x"), string(b"abc")

def bits_of(d): return struct.unpack(">Q", struct.pack(">d", d))[0]
def halves(n): return (n >> 32 & 0xFFFFFFFF, n & 0xFFFFFFFF)
def double_of(high, low): return struct.unpack(">d", struct.pack(">II", high, low))[0]
def fixnum(n): return type(n) is int
def flonum(n): return type(n) is float
def number(n): return fixnum(n) or flonum(n)
def fits(n): return LEAST <= n <= MOST

def shown(v):                           # as `show' in harness.scm
    if v is True: return "#t"
    if v is False: return "#f"
    if fixnum(v): return str(v)
    if flonum(v): return "nan" if v != v else "f%d:%d" % halves(bits_of(v))
    several = lambda name: name + ":[" + "".join(shown(p) + " " for p in v.parts) + "]"
    return {"symbol": lambda: v.parts[0], "null": lambda: "()", "char": lambda: "char:%d" % v.parts, "bignum": lambda: "bignum",
            "pair": lambda: "(%s . %s)" % (shown(v.parts[0]), shown(v.parts[1]))}.get(v.tag, lambda: several(v.tag) if v.parts or v.tag in ("string", "vector", "doubles") else v.tag)()

def data(v):                            # as `operand' in harness.scm reads it
    if v is True: return "#t"
    if v is False: return "#f"
    if fixnum(v): return str(v)
    if flonum(v): return "(f %d %d)" % halves(bits_of(v))
    if v.tag == "symbol": return v.parts[0]
    if v.tag == "null": return "()"
    if v.tag == "bignum": return "(bignum %s)" % " ".join(map(str, v.parts[1:]))
    return "(%s)" % " ".join([v.tag] + [data(p) for p in v.parts])

def code(v):                            # as a constant in a program
    if v is True: return "#t"
    if v is False: return "#f"
    if fixnum(v): return str(v)
    if flonum(v): return "(flo %d %d)" % halves(bits_of(v))
    return {"symbol": lambda: "'" + v.parts[0], "null": lambda: "'()", "string": lambda: '"%s"' % bytes(v.parts).decode(),
            "char": lambda: "#\\x%X" % v.parts}.get(v.tag, lambda: "'#(%s)" % " ".join(map(data, v.parts)))()

# ---- Errors: what %trap must be called with, and what lib/errors.scm makes of it

class Error(Exception):
    def __init__(self, kind, message, *irritants): self.kind, self.message, self.irritants = kind, message, irritants
    def __str__(self): return " ".join(["error", self.kind, self.message] + [shown(i) for i in self.irritants])
def overflow(*operands): return Error("overflow", "fixnum overflow:", *operands)
def wrong(op, what, *operands): return Error(op, "%s: %s:" % (called.get(op, op), what), *operands)
called = {"byte-ref": "string-ref/byte-ref", "byte-set!": "string-set!/byte-set!", "symbol-name": "symbol->string/symbol-name"}

def answer(model, operands):
    try: return shown(model(*operands))
    except Error as e: return str(e)

# ---- Operands

def fixnums(*l): return [n for n in dict.fromkeys(l) if fits(n)]
near = lambda n: (n - 1, n, n + 1)
INTEGERS = fixnums(0, 1, -1, 2, -2, 3, 7, -7, 8, 10, 60, 61, 64, 255, 256, -256, *near(2 ** 31), -2 ** 31, -2 ** 31 - 1, *near(2 ** 32), -2 ** 32, *near(2 ** 53), *near(-2 ** 53),
                   2 ** 30, -2 ** 30, 0x5555555555, MOST, MOST - 1, LEAST, LEAST + 1, MOST // 2, MOST // 2 + 1, LEAST // 2, LEAST // 2 - 1)
FEW_INTEGERS = fixnums(0, 1, -1, 2 ** 31, -2 ** 32, MOST, LEAST)
# Two factors whose product is at the edge of 32, 53, 61, 64 bits, or of the fixnums; also when one of them, or the product, has a tag of 3 bits
def factors():
    l = []
    for edge in (2 ** 31, 2 ** 32, 2 ** 53, 2 ** 60, 2 ** 61, 2 ** 63, 2 ** 64, 2 ** 67, MOST + 1):
        root = math.isqrt(edge)
        for a in (2, 3, 10, 2 ** 15 + 1, 2 ** 28 - 1, 2 ** 30, 2 ** 31, 2 ** 31 + 1, 2 ** 32, root, root + 1):
            for b in near(edge // a): l += [(a, b), (-a, b), (a, -b), (-a, -b)]
    l = [p for p in dict.fromkeys(l) if fits(p[0]) and fits(p[1])]
    return Cases(l, [("factors", l)])

def below(d): return math.nextafter(d, 0.)
two_to = lambda n: math.ldexp(1., n)
# docs/VALUES.md: a word can have doubles of magnitude 2^-255 to 2^257, and those below 2^-767; the others need a box
FLONUMS = [0., -0., 1., -1., .5, -.5, 1.5, 2.5, -2.5, 3., .1, .3, 1e10, inf, -inf, nan, 5e-324, -5e-324, below(two_to(-1022)), two_to(-1022), sys.float_info.max, -sys.float_info.max,
           below(two_to(-767)), two_to(-767), -two_to(-767), two_to(-256), below(two_to(-255)), two_to(-255), below(two_to(257)), two_to(257), -two_to(257), 1e300, 1e-300, two_to(52) + .5, two_to(53) - 1, two_to(53), two_to(53) + 2,
           float(MOST), -float(MOST), two_to(63), -two_to(63), two_to(64)]
FEW_FLONUMS = [0., -0., -2.5, inf, nan, 5e-324, 1e300]
OTHERS = [x, abc, True, null, char(97), vector(1), pair(1, 2)]                                          # no numbers
ZOO = [0, 1, -1, MOST, LEAST, 0., -0., 1.5, inf, nan, 1e300, 5e-324, True, False, null, void, eof, char(0), char(97), char(0x10FFFF), x, string(b""), abc, vector(), vector(1),
       doubles(), doubles(1.5), pair(1, 2), procedure, Value("point", 1, 2), Value("spot", x, 1.5, 1e300), Value("ratio", 1, 3), Value("complex", 1., -0.)]
if WORDS: ZOO += [bignum(2 ** 61), bignum(-2 ** 130)]

class Cases(list):                      # lists of operands, that remember the lists they are all pairs of: so the program needs these only once
    def __init__(self, cases, parts=None): super().__init__(cases); self.parts = parts or [("each", list(cases))]
    def __add__(self, other): return Cases(list(self) + list(other), self.parts + (other.parts if isinstance(other, Cases) else [("each", list(other))]))
def pairs(l, m): return Cases([(a, b) for a in l for b in m], [("cross", l, m)])
def ones(l): return Cases([(v,) for v in l])
def products(l, m): return Cases([a + b for a in l for b in m], [("products", l, m)])        # the same for lists of operands
def calls(cases, forms):
    lines = ["(let ((forms %s))" % forms]
    for p in cases.parts if isinstance(cases, Cases) else [("each", cases)]:
        if p[0] == "cross": lines.append("  (cross forms '(%s) '(%s))" % (" ".join(map(data, p[1])), " ".join(map(data, p[2]))))
        elif p[0] == "products": lines.append("  (products forms '(%s)\n    '(%s))" % tuple(" ".join("(%s)" % " ".join(map(data, c)) for c in l) for l in p[1:]))
        elif p[0] == "factors": lines.append("  (apply each forms factors)")
        elif p[1]: lines += ["  (each forms"] + ["    '(%s)" % " ".join(map(data, c)) for c in p[1]] + ["  )"]
    return lines + [")"]

blocks, covered, macros, definitions = [], set(), [], ["(define branch 0)"]
FACTORS = factors()
definitions.append("(define factors '(%s))" % "\n  ".join("(%d %d)" % p for p in FACTORS))

# ---- Blocks: a name, the lines of the program, and (what this case is, what it must give) for each line of output


def block(name, lines, expected): blocks.append(("# " + name, lines, expected))
def text(op, operands): return "(%s)" % " ".join([op] + [data(o) for o in operands])
def cover(*ops): covered.update(ops)
failures_of = {}                        # operation -> what is blamed in the cases that fail
def note_failures(op, expected):
    for case, want in expected:
        if want.startswith("error "): failures_of.setdefault(op, set()).add(want.split(" ")[1])

LETTERS = "a b c d".split()
def form(name, letters, body): return '(cons "%s" (lambda (%s) %s))' % (name, " ".join(letters), body)
tree = 0
IN_DIRECT = "car %fx+ %fx- %fx* %fl+ %fl/ %fl< %fx< quotient shift-left vector-ref f64vector-ref byte-ref fixnum->flonum flonum->fixnum flsqrt integer->char".split()
def forms(op, n, kind, typed=False):
    """The ways to write an operation. The first defines what is printed; the names of others are, too, if they give something else."""
    global tree
    letters = LETTERS[:n]; call = "(%s)" % " ".join([op] + letters); l = [form("value", letters, call)]
    if kind == "test":
        l += [form("branch", letters, "(begin (if %s (set! branch 1) (set! branch 2)) (eq? branch 1))" % call)]
        if n == 2: l += [form("branch if not", letters, "(begin (if (not %s) (set! branch 1) (set! branch 2)) (eq? branch 2))" % call)]      # not the opposite operation: nans
    if kind == "double": l += [form("double", letters, "(let ((r %s)) (halves (flonum-high r) (flonum-low r)))" % call)]
    if typed:                           # what src/improve.scm makes of it if it knows the types
        flonum_result = "(let ((r %s)) (if (flonum? r) (halves (flonum-high r) (flonum-low r)) r))" % call if kind != "test" else "(if %s #t #f)" % call
        tests = [[("fixnum?", "flonum?")[i >> j & 1] for j in range(n)] for i in range(2 ** n)]
        l += [form("types known", letters, "(cond %s (else %s))" % (" ".join("((and %s) %s)" % (" ".join("(%s %s)" % t for t in zip(ts, letters)), flonum_result) for ts in tests), call)),
              form("one type known", letters, "(cond ((fixnum? a) %s) ((flonum? a) %s) (else %s))" % (call, flonum_result, call))]
    if typed or op in IN_DIRECT:        # a recursion that branches becomes a direct function: docs/DIRECT.md
        tree += 1
        l += ['(cons "direct" (lambda (%s) (direct-%d 2 %s)))' % (" ".join(letters), tree, " ".join(letters))]
        definitions.append("(define (direct-%d n %s) (if (%%fx= n 0) %s (begin (direct-%d (%%fx- n 1) %s) (direct-%d (%%fx- n 1) %s))))"
                           % ((tree, " ".join(letters), call) + 2 * (tree, " ".join(letters))))
    return "(list %s)" % "\n    ".join(l)

def each(op, kind, model, cases, typed=False, use=None):
    cover(op); n = len(cases[0])
    expected = [(text(op, c), answer(model, c)) for c in cases]
    note_failures(op, expected)
    block(op, calls(cases, forms(use or op, n, kind, typed)), expected)
def cross(op, kind, model, l, m=None, typed=False, more=()): each(op, kind, model, pairs(l, m or l) + list(more) if not isinstance(more, Cases) else pairs(l, m or l) + more, typed)
def constants(op, kind, model, l, m, few_l, few_m):       # one operand is in the code, then both. One procedure has all constants, and k says which
    call = lambda a, b: "(if (%s %s %s) #t #f)" % (op, a, b) if kind == "test" else "(%s %s %s)" % (op, a, b)
    choice = lambda l: "(case k %s)" % "\n  ".join("((%d) %s)" % c for c in enumerate(l))
    block(op + ", the second is a constant", ["(known (lambda (k a) %s)\n  %d '(%s))" % (choice(call("a", code(b)) for b in few_m), len(few_m), " ".join(map(data, l)))],
          [(text(op, (a, b)), answer(model, (a, b))) for a in l for b in few_m])
    block(op + ", the first is a constant", ["(known (lambda (k b) %s)\n  %d '(%s))" % (choice(call(code(a), "b") for a in few_l), len(few_l), " ".join(map(data, m)))],
          [(text(op, (a, b)), answer(model, (a, b))) for b in m for a in few_l])
    cases = [(call(code(a), code(b)), text(op, (a, b)), answer(model, (a, b))) for a in few_l for b in few_m]
    fine, failing = [c for c in cases if not c[2].startswith("error")], [c for c in cases if c[2].startswith("error")]
    fine = [fine[i:i + 20] for i in range(0, len(fine), 20)]
    block(op + ", constants", ["(known (lambda (k a) %s)\n  %d '(0))" % (choice([c[0] for c in failing] + ["(vector %s)" % " ".join(c[0] for c in l) for l in fine]), len(failing) + len(fine))],
          [c[1:] for c in failing] + [(" ".join(c[1] for c in l), "vector:[%s]" % "".join(c[2] + " " for c in l)) for l in fine])

# ---- Models: what the documents say, in Python

def checked(n, *operands):
    if fits(n): return n
    raise overflow(*operands)
def wrapped(n): return (n - LEAST) % 2 ** BITS + LEAST
def signed(n): return (n + 2 ** 63) % 2 ** 64 - 2 ** 63
def quotient(a, b): return abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)
def remainder(a, b): return a - b * quotient(a, b)
def divided(a, b):                      # Python has no division of a flonum by zero
    if b != 0. or a != a: return a / b if b != 0. else nan
    return nan if a == 0. else math.copysign(inf, a) * math.copysign(1., b)
def multiplied(a, b): return a * b
def floor(a): return a if a != a or math.isinf(a) or a == 0. else float(math.floor(a)) if abs(a) < 2. ** 53 else a
def root(a): return a if a != a or a == 0. else nan if a < 0. else math.sqrt(a)

def arithmetic(op, exact, inexact):
    def f(a, b):
        if fixnum(a) and fixnum(b): return exact(a, b)
        if not (number(a) and number(b)): raise wrong(op, "not both numbers", a, b)
        return inexact(float(a), float(b))
    return f
def division(a, b):
    if b == 0: raise wrong("/", "division by zero", a, b)
    return checked(quotient(a, b), a, b) if a % b == 0 else float(a) / float(b)
def negation(minus_one, b):
    if fixnum(b): return checked(-b, b)
    if not flonum(b): raise wrong("-", "not a number", b)
    return -b
add, subtract, multiply = lambda a, b: a + b, lambda a, b: a - b, lambda a, b: a * b
ARITHMETIC = {"+": add, "-": subtract, "*": multiply}
COMPARISONS = {"=": lambda a, b: a == b, "<": lambda a, b: a < b, ">": lambda a, b: a > b, "<=": lambda a, b: a <= b, ">=": lambda a, b: a >= b}
def of_fixnums(op, f):
    def g(a, b):
        if not (fixnum(a) and fixnum(b)): raise wrong(op, "not both fixnums", a, b)
        return f(a, b)
    return g
def of_type(op, test, what, f):         # one operand
    def g(a):
        if not test(a): raise wrong(op, what, a)
        return f(a)
    return g
def tagged(*tags): return lambda v: isinstance(v, Value) and v.tag in tags
def shift(op, f):
    def g(a, n):
        if not 0 <= n <= 60: raise wrong(op, "cannot shift by so many bits", a, n)
        return f(a, n)
    return of_fixnums(op, g)
def index(op, tag, i, v):               # of a string, or a vector
    if not tagged(tag)(v): raise wrong(op, "bad argument" if tag == "doubles" else "not a " + tag, v, i)
    if not fixnum(i): raise wrong(op, "bad argument" if tag == "doubles" else "not an index", v, i)
    if not 0 <= i < len(v.parts): raise wrong(op, "bad argument" if tag == "doubles" else "index out of range", v, i)
def reference(op, tag):
    def g(v, i): index(op, tag, i, v); return v.parts[i]
    return g
def replaced(v, i, new): return Value(v.tag, *v.parts[:i], new, *v.parts[i + 1:])
def assignment(op, tag, right, what):
    def g(v, i, new):
        index(op, tag, i, v)
        if not right(new): raise wrong(op, what, v, i)
        return replaced(v, i, new)
    return g

exec(open(os.path.join(here, "table.py")).read())

# ---- The program, the comparison, and the proof that nothing is forgotten

def read(file):                         # the lists of a file in Scheme, as Python's
    stack = [[]]
    for t in re.findall(r';[^\n]*|"(?:\\.|[^"\\])*"|#\\.[a-zA-Z0-9]*|[()\'`]|[^\s()\'`";]+', open(os.path.join(here, "../..", file)).read()):
        if t[0] == ";" or t in "'`": continue
        if t == "(": stack.append([])
        elif t == ")": l = stack.pop(); stack[-1].append(l)
        else: stack[-1].append(t)
    return stack[0]
def defined(name, file): return next(f[2] for f in read(file) if f[:2] == ["define", name])

def checked_operations():
    def lists(x):
        if isinstance(x, list):
            if len(x) >= 2 and isinstance(x[0], str) and isinstance(x[1], list) and x[1] and all(isinstance(t, list) and t and t[0][0] in "%abcdefghijklmnopqrstuvwxyz" and t[0][-1] == "?" and all(n.isdigit() for n in t[1:]) for t in x[1]): yield x
            else:
                for y in x: yield from lists(y)
    return list(lists(defined("operation-checks", "src/checks.scm")))
two_ways = ["quotient", "/", "symbol-value"]

if "--forgotten" in sys.argv:
    names = [p[0] for p in defined("primitive-list", "src/prims.scm")] + [p[0] for p in defined("runtime-procedures", "src/prims.scm")]
    low = [(r[0], tuple(r[1])) for r in defined("low-operations", "src/low.scm")]
    bad = ["the table does not have it, and does not say why: %s" % n for n in names if n not in covered and n not in excused]
    bad += ["the table does not have the low-level operation %s of %s" % (n, " ".join(t)) for n, t in low if (n, t) not in covered]
    bad += ["excused, but the table has it: %s" % n for n in excused if n in covered]
    bad += ["there is no such primitive any more: %s" % (n,) for n in list(covered) + list(excused) if n not in names and n not in low and n not in also]
    for op in [e[0] for e in checked_operations()]:      # src/checks.scm: each that tests something must have been seen to fail, and to blame what blame-for says
        if op in names and op not in excused and not failures_of.get(op): bad.append("%s can fail, but no case of the table does" % op)
    for op in two_ways:
        if len(failures_of.get(op, ())) < 2: bad.append("%s can fail in two ways, and the table does not have both" % op)
    print("\n".join(bad) if bad else "all %d primitives and %d low-level operations: %d are in the table, for %d there is a reason why not"
          % (len(names), len(low), len(names) + len(low) - len(excused), len(excused)))
    sys.exit(1 if bad else 0)
if "--arrived" in sys.argv:             # what `tower --to segments' prints of our program: does each back end really get each operation, or has the compiler replaced all?
    there = set(re.findall(r"\(([^\s()']+)", open(sys.argv[sys.argv.index("--arrived") + 1]).read()))
    variants = {e[0] for e in checked_operations()} | {"%any+", "%any-", "%any*"}                 # these become a %check and another operation: src/settle.scm
    gone = [p[0] for p in defined("primitive-list", "src/prims.scm") if p[0] in covered and p[0] not in there and p[0] not in variants]
    if gone: print("the program has no such operation when a back end gets it: " + " ".join(gone))
    sys.exit(1 if gone else 0)
if "--program" in sys.argv:
    with open(sys.argv[sys.argv.index("--program") + 1], "w") as f:
        f.write(open(os.path.join(here, "harness.scm")).read() + "\n".join(macros + definitions) + "\n")
        for name, lines, expected in blocks: f.write('\n(block "%s" (lambda ()\n%s))\n' % (name[2:], "\n".join(lines)))
        f.write('(block "end" (lambda () #t))\n')
if "--check" in sys.argv:
    got = open(sys.argv[sys.argv.index("--check") + 1], errors="replace").read().split("\n# ")
    got = [(b.split("\n")[0].removeprefix("# "), b.rstrip("\n").split("\n")[1:]) for b in got]
    failures = count = 0; failed = {}
    def fail(message):
        global failures
        failures += 1
        name = message.split("\n")[0]
        failed[name] = failed.get(name, 0) + 1
        if failed[name] <= 3 and len(failed) <= 30: print(message[:500])
    for i, (name, lines, expected) in enumerate(blocks + [("# end", [], [])]):
        if i >= len(got) or got[i][0] != name[2:]: fail("%s: the program did not come here" % name[2:]); break
        results = got[i][1]
        for (case, want), result in zip(expected, results):
            count += 1
            if result != want: fail("%s\n    %s\n    is        %s\n    should be %s" % (name[2:], case, result, want))
        if len(results) != len(expected): fail("%s: %d results instead of %d; the last: %s" % (name[2:], len(results), len(expected), results[-1:]))
    if failures: print("%d of %d differ: " % (failures, count) + ", ".join("%s %d" % f for f in failed.items())); sys.exit(1)
    print("%d cases in %d blocks: ok" % (count, len(blocks)))
