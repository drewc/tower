# The low level, docs/LOWLEVEL.md: words of 64 bits, doubles, and 128 bits without a sign. Only for targets that have words in memory. Read by table.py.

U = 2 ** 64
FEW_WORDS = [0, -1, -7, 2 ** 32, 2 ** 60 - 1]                        # constants of the low level have at most 61 bits
WORDS_64 = [0, 1, -1, 2, 3, 7, -7, 8, 10, 255, 256, 2 ** 31 - 1, 2 ** 31, -2 ** 31, -2 ** 31 - 1, 2 ** 32 - 1, 2 ** 32, -2 ** 32, 2 ** 32 + 1, 2 ** 53 - 1, 2 ** 53, 2 ** 53 + 1, -2 ** 53 - 1,
            2 ** 60 - 1, 2 ** 60, -2 ** 60, -2 ** 60 - 1, 2 ** 61, 2 ** 62, 2 ** 63 - 1, 2 ** 63 - 2, -2 ** 63, -2 ** 63 + 1, 0x0123456789ABCDEF, signed(0xFEDCBA9876543210), 3037000499, 3037000500]
WIDES = [0, 1, 2, U // 2 - 1, U // 2, U - 1, U, U + 1, 2 ** 65, 2 ** 95, 2 ** 96 - 1, 2 ** 124 + 2 ** 64 - 1, 2 ** 127 - 1, 2 ** 127, 2 ** 128 - 1, 2 ** 128 - U, 2 ** 128 - U + 1, 2 ** 120 + 5]

def word_text(n): return "w%d:%d" % halves(n % U)
def result_text(kind, v): return {"word": lambda: word_text(v), "double": lambda: shown(float(v)), "test": lambda: shown(v), "value": lambda: shown(v),
                                  "wide": lambda: word_text(v >> 64) + " " + word_text(v)}[kind]()
def in_memory(type, v):                  # an operand: its halves
    l = halves(bits_of(v)) if type == "double" else halves(v % U) if type == "word" else halves(v >> 64) + halves(v % U)
    return "(%s)" % " ".join(map(str, l))
count_low = 0
def low(op, types, kind, model, cases, few=None):
    """few: a list of constants for each operand; those that are not None are in the code."""
    global count_low
    covered.add((op, tuple(types)))
    place, loads = 0, []
    for t in types:
        at = "(+ p %d)" % place if place else "p"
        loads.append({"word": "(load %s)" % at, "double": "(load-double %s)" % at,
                      "wide": "(+ (shift-left (word->wide (load %s)) 64) (load (+ p %d)))" % (at, place + 8)}[t])
        place += 16 if t == "wide" else 8
    def store(call, at="q", next="(+ q 8)"):
        return {"word": "(store! %s %s)" % (at, call), "test": "(store! %s (if %s 1 0))" % (at, call), "double": "(store-double! %s %s)" % (at, call),
                "wide": "(let ((r %s)) (store! %s (low-word r)) (store! %s (high-word r)))" % (call, at, next)}[kind]
    def define(body, result="void"):
        global count_low
        count_low += 1
        definitions.append("(define-primitive (low-%d (in value) (out value)) %s (let ((p (string-object-bytes in)) (q (string-object-bytes out))) %s))" % (count_low, result, body))
        return "low-%d" % count_low
    lines = []
    def low_calls(forms, cases):
        parts = []
        for p in cases.parts if isinstance(cases, Cases) else [("each", cases)]:
            if p[0] == "cross": parts.append("  (low-cross forms '%s '(%s) '(%s))" % (kind, " ".join(in_memory(types[0], v) for v in p[1]), " ".join(in_memory(types[1], v) for v in p[2])))
            else: parts += ["  (low forms '%s" % kind] + ["    '(%s)" % " ".join(map(in_memory, types, c)) for c in p[1]] + ["  )"]
        return ["(let ((forms %s))" % forms] + parts + [")"]
    call = lambda operands: "(%s)" % " ".join([op] + operands)
    letters = LETTERS[:len(types)]
    bound = lambda body: "(let (%s) %s)" % (" ".join("(%s %s)" % b for b in zip(letters, loads)), body)
    if kind == "test":
        names = [define(call(loads), "value"), define(bound("(if %s 1 2)" % call(letters)).replace("(if ", "(word->fixnum (if ", 1)[:-1] + "))", "value")]
        names[1] = "(lambda (in out) (= 1 (%s in out)))" % names[1]
        names.append("(lambda (in out) (= 0 (%s in out)))" % define(bound("(let ((r 0)) (if (not %s) (set! r 2)) (word->fixnum r))" % call(letters)), "value"))
    else: names = [define(store(call(loads))), define(bound(store(call(letters))))]
    if kind != "test": names[1] = "(lambda (in out) (%s in out))" % names[1]
    lines += low_calls("(list %s)" % " ".join('(cons "%s" %s)' % (("", "variables", "branch if not")[i], n) for i, n in enumerate(names)), cases)
    described = lambda c: "(%s)" % " ".join([op] + [str(v) if t != "double" else "%r" % v for t, v in zip(types, c)])
    block("low level: %s of %s" % (op, " ".join(types)), lines, [(described(c), result_text(kind, model(*c))) for c in cases])
    if not few: return
    # Constants in the code, for one operand, and for all. One procedure has all of them, and gives as many results
    size = 16 if kind == "wide" else 8
    def constants(name, operands, rows):                 # operands: in the program, for each result; rows: (operands in memory, cases)
        nonlocal lines
        lines = []
        f = define(" ".join(store(call(list(o)), "(+ q %d)" % (size * i), "(+ q %d)" % (size * i + 8)) for i, o in enumerate(operands)))
        lines.append("(low-known %s %d '%s '(%s))" % (f, len(operands), kind, "\n  ".join("(%s)" % " ".join(map(in_memory, types, r[0])) for r in rows)))
        block("low level: %s of %s, %s" % (op, " ".join(types), name), lines,
              [(described(c), word_text(int(model(*c))) if kind == "test" else result_text(kind, model(*c))) for r in rows for c in r[1]])
    key = lambda c: tuple(map(shown, c))
    there = set(map(key, cases))
    if len(types) == 2:
        for i, l in enumerate(few):
            if not l: continue
            put = lambda v, other: (v, other) if i == 0 else (other, v)
            rows = [(c, [put(v, c[1 - i]) for v in l]) for c in {shown(c[1 - i]): c for c in cases}.values()]
            constants("operand %d is a constant" % (i + 1), [put(code(v), loads[1 - i]) for v in l], [r for r in rows if all(key(c) in there for c in r[1])])
    if all(few):
        chosen = [c for c in (pairs(*few) if len(few) == 2 else ones(few[0])) if key(c) in there]
        constants("constants", [tuple(map(code, c)) for c in chosen], [(cases[0], chosen)])

if WORDS:
    all_words = pairs(WORDS_64, WORDS_64)
    two = ("word", "word")
    s64 = lambda f: lambda a, b: signed(f(a, b))
    for op, f in (("+", add), ("-", subtract), ("*", multiply), ("bitwise-and", lambda a, b: a & b), ("bitwise-or", lambda a, b: a | b), ("bitwise-xor", lambda a, b: a ^ b)):
        low(op, two, "word", s64(f), all_words, (FEW_WORDS, FEW_WORDS))
    divisible = pairs([a for a in WORDS_64 if a != -2 ** 63], [b for b in WORDS_64 if b != 0]) + pairs([-2 ** 63], [b for b in WORDS_64 if b not in (0, -1)])      # the others have no answer
    DIVISORS = [1, -1, 7, -8, 2 ** 31, 2 ** 32]
    low("quotient", two, "word", quotient, divisible, (FEW_WORDS, DIVISORS))
    low("remainder", two, "word", remainder, divisible, (FEW_WORDS, DIVISORS))
    for op, f in list(COMPARISONS.items()) + [("eq?", lambda a, b: a == b), ("unsigned<", lambda a, b: a % U < b % U)]: low(op, two, "test", f, all_words, (FEW_WORDS, FEW_WORDS))
    shifts = pairs(WORDS_64, [0, 1, 3, 4, 31, 32, 33, 60, 61, 62, 63])
    SHIFTS = [0, 1, 31, 32, 60, 63]
    low("shift-left", two, "word", lambda a, n: signed(a << n), shifts, (FEW_WORDS, SHIFTS))
    low("shift-right", two, "word", lambda a, n: a >> n, shifts, (FEW_WORDS, SHIFTS))
    low("unsigned-shift-right", two, "word", lambda a, n: signed(a % U >> n), shifts, (FEW_WORDS, SHIFTS))
    low("-", ("word",), "word", lambda a: signed(-a), ones(WORDS_64)); covered.discard(("-", ("word",))); covered.add(("%negate", two))
    some = ones([w for w in WORDS_64 if w != 0])
    low("count-leading-zeros", ("word",), "word", lambda a: 64 - (a % U).bit_length(), some, (FEW_WORDS[1:],))
    low("count-trailing-zeros", ("word",), "word", lambda a: ((a % U) & -(a % U)).bit_length() - 1, some, (FEW_WORDS[1:],))

    all_doubles, two_doubles = pairs(FLONUMS, FLONUMS), ("double", "double")
    for op, f in (("+", add), ("-", subtract), ("*", multiply), ("/", divided), ("%fl*alone", multiply)): low(op, two_doubles, "double", f, all_doubles, (FEW_FLONUMS, FEW_FLONUMS))
    for op, f in COMPARISONS.items(): low(op, two_doubles, "test", f, all_doubles, (FEW_FLONUMS, FEW_FLONUMS))
    low("-", ("double",), "double", lambda a: -a, ones(FLONUMS)); covered.discard(("-", ("double",))); covered.add(("%negate", two_doubles))
    low("flsqrt", ("double",), "double", root, ones(FLONUMS))
    low("flfloor", ("double",), "double", floor, ones(FLONUMS + [2.9, -2.9, -.1, -two_to(52) + .5]))
    low("word->double", ("word",), "double", float, ones(WORDS_64 + [2 ** 54 + 2, 2 ** 54 + 6, 2 ** 63 - 512, 2 ** 63 - 513, -2 ** 63 + 1024]), (FEW_WORDS,))
    low("double->word", ("double",), "word", math.trunc, ones([a for a in FLONUMS if abs(a) < 2. ** 63] + [2.9, -2.9, -two_to(63), below(two_to(63)), two_to(62), 1e15 + .5]))

    wide, wide_word, two_wides = lambda f: lambda a, b: f(a % U if a < 0 else a, b % U if b < 0 else b) % 2 ** 128, ("wide", "word"), ("wide", "wide")
    low("wide*", two, "wide", wide(multiply), all_words, (FEW_WORDS, FEW_WORDS))
    low("word->wide", ("word",), "wide", lambda a: a % U, ones(WORDS_64), (FEW_WORDS,))
    for op, f in (("+", add), ("-", subtract)):
        low(op, two_wides, "wide", wide(f), pairs(WIDES, WIDES))
        low(op, wide_word, "wide", wide(f), pairs(WIDES, WORDS_64), (None, FEW_WORDS))
    low("<", two_wides, "test", lambda a, b: a < b, pairs(WIDES, WIDES))
    low("low-word", ("wide",), "word", lambda a: a % U, ones(WIDES))
    low("high-word", ("wide",), "word", lambda a: a >> 64, ones(WIDES))
    counts = [0, 1, 4, 31, 32, 60, 63, 64, 65, 100, 127]
    low("shift-left", wide_word, "wide", lambda a, n: (a << n) % 2 ** 128, pairs(WIDES, counts), (None, counts))
    low("unsigned-shift-right", wide_word, "wide", lambda a, n: a >> n, pairs(WIDES, counts), (None, counts))
    low("quotient", wide_word, "word", lambda a, b: a // (b % U), [(a, b) for a, b in pairs(WIDES + [10 ** 30, 2 ** 119 + 12345], WORDS_64) if b != 0 and a // (b % U) < U], (None, [7, 2 ** 31, 2 ** 60 - 1]))

    # Values, and memory. What a load or a store does, the cases above have used; here are places, bytes, and what must stay as it is.
    covered.update({("eq?", ("value", "value")), ("value->word", ("value",)), ("word->value", ("word",)), ("load", ("word",)), ("store!", two), ("store-value!", two), ("load-byte", ("word",)),
                    ("store-byte!", two), ("load-double", ("word",)), ("store-double!", ("word", "double")), ("copy-bytes!", ("word", "word", "word")),
                    ("load-float", ("word",)), ("store-float!", ("word", "double"))})      # four-byte floats: lib/gambit, tests/gerbil
    definitions += ["(define-primitive (low-eq? (a value) (b value)) value (eq? a b))", "(define-primitive (low-same (v value)) value (word->value (value->word v)))",
                    "(define-primitive (low-byte (s value) (i value)) value (word->fixnum (load-byte (+ (string-object-bytes s) (fixnum->word i)))))",
                    "(define-primitive (low-set-byte! (s value) (i value) (n value)) void (store-byte! (+ (string-object-bytes s) (fixnum->word i)) (fixnum->word n)))",
                    "(define-primitive (low-copy! (s value) (to value) (from value) (n value)) void (copy-bytes! (+ (string-object-bytes s) (fixnum->word to)) (+ (string-object-bytes s) (fixnum->word from)) (fixnum->word n)))",
                    "(define-layout (low-vector value 2) (header word) (first value) (second value))",
                    "(define-primitive (low-first! (v value) (x value)) void (store-value! (+ (value->word v) 6) (value->word x)))",
                    "(define-primitive (low-swap-doubles! (s value)) void (let* ((p (string-object-bytes s)) (a (load-double p)) (b (load-double (+ p 8)))) (store-double! p b) (store-double! (+ p 8) a)))"]
    cross("low-eq?", "test", lambda a, b: type(a) is type(b) and a == b, UNIQUE)
    each("low-same", "value", lambda v: v, ones(ZOO))
    each("low-byte", "value", lambda s, i: s.parts[i], [(EIGHT, i) for i in range(8)] + [(NINE, 8)])
    each("changed-low-set-byte!", "value", lambda s, i, n: replaced(s, i, n % 256), [(s, i, n) for s in (EIGHT, NINE) for i in (0, 7) for n in (0, 255, 256, 511, -1, MOST, LEAST)])
    def copied(s, to, start, n): l = list(s.parts); l[to:to + n] = s.parts[start:start + n]; return string(l)
    TWENTY = string(range(1, 21))
    each("changed-low-copy!", "value", copied, [(TWENTY, to, start, n) for to in (0, 1, 3, 8) for start in (0, 1, 3, 8) for n in (0, 1, 7, 8, 9, 12)])
    each("changed-low-first!", "value", lambda v, new: vector(new, 2), [(vector(1, 2), v) for v in ZOO])
    swap = lambda a, b: string(struct.pack("<dd", a, b))
    each("changed-low-swap-doubles!", "once", lambda s: string(s.parts[8:] + s.parts[:8]), [(swap(a, 1.5),) for a in FLONUMS if a == a])
    macros += ["(define-macro (changed-%s v . l) `(begin (%s ,v ,@l) ,v))" % (op, op) for op in ("low-set-byte!", "low-copy!", "low-first!", "low-swap-doubles!")]
    also |= {"low-eq?", "low-same", "low-byte", "changed-low-set-byte!", "changed-low-copy!", "changed-low-first!", "changed-low-swap-doubles!"}
