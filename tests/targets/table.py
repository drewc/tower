# The table: every primitive, and what it gives. Read by cases.py, which has the operands (INTEGERS ...), the models (`of_fixnums' ...) and these forms:
#     each(op, kind, model, cases)         one case for each list of operands
#     cross(op, kind, model, l, m)         for all pairs of l and m
#     constants(op, kind, model, l, m, few_l, few_m)       with operands that are in the code
# kind: value, test, double (a flonum, that may stay in a register), effect, or once (an effect that is another one the second time). A model returns what the operation must give, or raises an Error.
# An operation whose name begins with % gets only what it is made for: src/prims.scm says what that is.

# ---- Pairs

NO_PAIRS = [v for v in ZOO if not tagged("pair")(v)]
A_PAIR = [(pair(1, x),), (pair(1.5, null),), (pair(pair(1, 2), 1e300),)]
for op, i in (("car", 0), ("cdr", 1)):
    each(op, "value", of_type(op, tagged("pair"), "not a pair", lambda p, i=i: p.parts[i]), A_PAIR + ones(NO_PAIRS))
    each("%" + op, "value", lambda p, i=i: p.parts[i], A_PAIR)
each("cons", "value", pair, pairs(ZOO, [0, 1e300]) + pairs([1, 5e-324], ZOO))
for op, i in (("set-car!", 0), ("set-cdr!", 1)):
    def set_part(p, v, i=i, op=op):
        if not tagged("pair")(p): raise wrong(op, "not a pair", p, *(() if v is False else (v,)))
        return pair(v, p.parts[1]) if i == 0 else pair(p.parts[0], v)
    each(op, "effect", set_part, pairs([pair(1, 2)], ZOO) + pairs(NO_PAIRS, [7, False]), use="changed-" + op)
    each("%" + op, "effect", set_part, pairs([pair(1, 2)], ZOO), use="changed-%" + op)
# (changed-OP v operand ...): do it, then return v
EFFECTS = {"set-car!": 2, "set-cdr!": 2, "%set-car!": 2, "%set-cdr!": 2}
cover("%open-pair", "%open?")
block("%open-pair", ["(folded (lambda () (let ((p (%open-pair 1))) (vector (%open? p) (car p) (begin (%set-cdr! p '(2)) (%open? p)) (cdr p)))) (lambda () (%open? (cons 1 '()))))"],
      [("an open pair, and then closed", shown(vector(True, 1, False, pair(2, null)))), ("a closed pair", "#f")])

# ---- Types

TYPES = {"pair?": ["pair"], "null?": ["null"], "char?": ["char"], "symbol?": ["symbol"], "string?": ["string"], "vector?": ["vector"], "procedure?": ["procedure"],
         "record?": ["point", "spot"], "bignum?": ["bignum"], "ratio?": ["ratio"], "f64vector?": ["doubles"], "%flcomplex?": ["complex"]}
for op, tags in TYPES.items(): each(op, "test", tagged(*tags), ones(ZOO))
each("fixnum?", "test", fixnum, ones(ZOO))
each("flonum?", "test", flonum, ones(ZOO + FLONUMS))
UNIQUE = [0, 1, -1, MOST, LEAST, True, False, null, void, eof, char(0), char(97), x, symbol("y")]
cross("eq?", "test", lambda a, b: type(a) is type(b) and a == b, UNIQUE)
constants("eq?", "test", lambda a, b: type(a) is type(b) and a == b, UNIQUE, UNIQUE, [0, -1, LEAST, False, null, char(97), x], [0, 1, MOST, True, null, char(0), x])
each("eq?", "test", lambda a, b: False, [(abc, abc), (vector(1), vector(1)), (abc, x), (0, 0.), (1.5, 2.5)])
block("void", ["(folded (lambda () (void)) (lambda () (eof-object)) (lambda () (eq? (void) (eof-object))))"], [("(void)", "void"), ("(eof-object)", "eof"), ("the same?", "#f")]); cover("void", "eof-object")

# ---- Generic arithmetic, and fixnums. `constants' only for the operations that programs write: with a type that is known, src/improve.scm makes the others of them.

NUMBERS = fixnums(0, 1, -1, 3, 2 ** 53 + 1, MOST, LEAST) + [0., -0., 1.5, -2.5, inf, nan, 1e300, 5e-324, two_to(53), -float(MOST)]
WRONG = pairs(OTHERS, [1, 1.5, x]) + pairs([1, 1.5, 0, 1e300], OTHERS)
ALL_KINDS = pairs(INTEGERS, INTEGERS) + pairs(FLONUMS, FLONUMS) + pairs(NUMBERS, NUMBERS) + WRONG
FEW_NUMBERS = [0, -1, MOST, LEAST, -0., 1.5, nan, 1e300]
for op, f in ARITHMETIC.items():
    exact = lambda a, b, f=f: checked(f(a, b), a, b)
    general = arithmetic(op, exact, f)
    each(op, "value", general, ALL_KINDS + FACTORS, typed=True)
    constants(op, "value", general, NUMBERS + OTHERS, NUMBERS + OTHERS, FEW_NUMBERS, FEW_NUMBERS)
    fine = lambda a, b, f=f: fits(f(a, b))
    cross("%fx" + op, "value", exact, INTEGERS, more=FACTORS)
    small = [n for n in INTEGERS if abs(n) < (2 ** (BITS // 2 - 1) if op == "*" else MOST // 2)]
    each("%any" + op, "value", f, pairs(small, small) + [p for p in ((MOST, 0), (LEAST, 0), (MOST, 1), (LEAST, 1), (LEAST, -1), (MOST, -1), (1, MOST), (LEAST // 2, 2)) if fine(*p)] + pairs(FEW_FLONUMS, FLONUMS) + pairs([3, -1], FLONUMS))
    name = {"+": "sum", "-": "difference", "*": "product"}[op]
    each("%%%s-fits?" % name, "test", lambda a, b, fine=fine: fixnum(a) and fixnum(b) and fine(a, b), pairs(INTEGERS, INTEGERS) + FACTORS + pairs([1, 1.5, abc], [2.5, 1, x]))
    each("%%fx-%s-fits?" % name, "test", fine, pairs(INTEGERS, INTEGERS) + FACTORS, use="fixnums-%%fx-%s-fits?" % name)
    wrap = lambda a, b, f=f: wrapped(f(a, b))
    cross("wrap" + op, "value", of_fixnums("wrap" + op, wrap), INTEGERS, more=FACTORS + pairs(OTHERS + [1.5], [1, x]) + pairs([1], OTHERS + [1.5, 1e300]))
    cross("%wrap" + op, "value", wrap, INTEGERS, more=FACTORS)
    constants("wrap" + op, "value", of_fixnums("wrap" + op, wrap), INTEGERS + [x], INTEGERS + [x], FEW_INTEGERS, FEW_INTEGERS)
    cross("%fl" + op, "double", f, FLONUMS)
general = arithmetic("/", division, divided)
each("/", "value", general, ALL_KINDS + [(12, 4), (12, -4), (-12, 5), (LEAST, 2), (LEAST, LEAST)], typed=True)
constants("/", "value", general, NUMBERS + OTHERS, NUMBERS + OTHERS, FEW_NUMBERS, FEW_NUMBERS)
cross("%fl/", "double", divided, FLONUMS)
# The program says (- x)
each("%negate", "value", negation, pairs([-1], INTEGERS + FLONUMS + OTHERS))
each("%fxnegate", "value", negation, pairs([-1], INTEGERS))
block("(- x)", ["(each (list (cons \"\" (lambda (a) (- a))) (cons \"if known\" (lambda (a) (cond ((fixnum? a) (- a)) ((flonum? a) (- a)) (else (- a))))))"]
      + ["  '(%s)" % data(n) for n in INTEGERS + FLONUMS + OTHERS] + [")"], [(text("-", (n,)), answer(negation, (-1, n))) for n in INTEGERS + FLONUMS + OTHERS])
block("(- x), constants", ["(folded"] + ["  (lambda () (- %s))" % code(n) for n in FEW_INTEGERS + FEW_FLONUMS] + [")"], [(text("-", (n,)), answer(negation, (-1, n))) for n in FEW_INTEGERS + FEW_FLONUMS])

for op, f in COMPARISONS.items():
    general = arithmetic(op, f, f)
    each(op, "test", general, ALL_KINDS, typed=True)
    constants(op, "test", general, NUMBERS + OTHERS, NUMBERS + OTHERS, FEW_NUMBERS, FEW_NUMBERS)
    cross("%fx" + op, "test", f, INTEGERS)
    cross("%fl" + op, "test", f, FLONUMS)

def quotients(op, f):
    def g(a, b):
        if not (fixnum(a) and fixnum(b)): raise wrong(op, "not both fixnums", a, b)
        if b == 0: raise wrong(op, "division by zero", a, b)
        return checked(f(a, b), a, b)
    return g
NOT_BOTH_FIXNUMS = pairs(OTHERS + [1.5, 1e300], [1, x]) + pairs([1], OTHERS + [1.5, 1e300])
for op, f in (("quotient", quotient), ("remainder", remainder)):
    cross(op, "value", quotients(op, f), INTEGERS, more=NOT_BOTH_FIXNUMS)
    constants(op, "value", quotients(op, f), INTEGERS + [x], INTEGERS + [x], FEW_INTEGERS, FEW_INTEGERS + [2, -2, 7, 10, 2 ** 30])
    positive = [n for n in INTEGERS if n > 0]
    cross("%fx" + op, "value", f, INTEGERS, positive)
for op, small, f in (("bitwise-and", "%fxand", lambda a, b: a & b), ("bitwise-or", "%fxor", lambda a, b: a | b), ("bitwise-xor", "%fxxor", lambda a, b: a ^ b)):
    cross(op, "value", of_fixnums(op, f), INTEGERS, more=NOT_BOTH_FIXNUMS)
    constants(op, "value", of_fixnums(op, f), INTEGERS + [x], INTEGERS + [x], FEW_INTEGERS, FEW_INTEGERS)
    cross(small, "value", f, INTEGERS)
COUNTS = [0, 1, 2, 3, 8, 28, 29, 30, 31, 32, 33, 52, 53, 59, 60]
for op, f in (("shift-left", lambda a, n: wrapped(a << n)), ("shift-right", lambda a, n: a >> n)):
    cross(op, "value", shift(op, f), INTEGERS, COUNTS + [-1, 61, 62, 63, 64, 256, MOST, LEAST], more=NOT_BOTH_FIXNUMS)
    constants(op, "value", shift(op, f), INTEGERS + [x], COUNTS + [-1, 61, 64, x], FEW_INTEGERS, [0, 1, 3, 31, 32, 60, 61, -1])
    cross("%" + op, "value", f, INTEGERS, COUNTS)
each("%index?", "test", lambda i, n: fixnum(i) and 0 <= i < n, pairs([-1, 0, 1, 2, 3, 4, MOST, LEAST, 0., 1.5, x, abc, True, null, char(0)], [0, 1, 3, MOST]))

# ---- Exact numbers that are not fixnums. Digits have 60 bits.

each("%ratio", "value", lambda n, d: Value("ratio", n, d), [(1, 3), (-1, 3), (MOST, 2), (LEAST, 3)])
for op, i in (("%numerator", 0), ("%denominator", 1)): each(op, "value", lambda r, i=i: r.parts[i], ones([Value("ratio", 1, 3), Value("ratio", -7, 2), Value("ratio", LEAST, MOST)]))
if WORDS:
    BIG = [bignum(n) for n in (2 ** 60, -2 ** 60, 2 ** 61 - 1, -2 ** 61, 2 ** 120, -2 ** 180 + 1, 3 ** 200)]
    each("%digit-count", "value", lambda b: len(b.parts) - 1, ones(BIG))
    each("%digit-ref", "value", lambda b, i: b.parts[1 + i], [(b, i) for b in BIG for i in range(len(b.parts) - 1)])
    each("%digit-set!", "effect", lambda b, i, n: n, [(b, i, n) for b in BIG[:5] for i in range(len(b.parts) - 1) for n in (0, 1, MOST)], use="changed-digit")
    each("%negative-bignum?", "test", lambda b: False, ones(BIG[:1] + BIG[4:5]))      # one that is negative, only the library can make: tests/numbers

# ---- Flonums

each("fixnum->flonum", "double", of_type("fixnum->flonum", fixnum, "bad argument", float), ones(INTEGERS + OTHERS + [1.5]))
each("%fixnum->flonum", "double", float, ones(INTEGERS))
def truncated(a):
    if a != a or math.isinf(a) or not fits(math.trunc(a)): raise wrong("flonum->fixnum", "bad argument", a)
    return math.trunc(a)
edge = float(MOST + 1)                   # is one too much; -edge fits
each("flonum->fixnum", "value", of_type("flonum->fixnum", flonum, "bad argument", truncated),
     ones(FLONUMS + [2.9, -2.9, .9999, -.9999, 1e15 + .5, edge, below(edge), -edge, below(-edge), math.nextafter(-edge, -inf), edge / 2, 4294967296.5] + OTHERS + [3]))
each("flsqrt", "double", of_type("flsqrt", flonum, "bad argument", root), ones(FLONUMS + [4., 2., -4.] + OTHERS + [4]))
each("flfloor", "double", of_type("flfloor", flonum, "bad argument", floor), ones(FLONUMS + [2.9, -2.9, -.1, two_to(52) - .5, -two_to(52) + .5, two_to(31) + .5, -two_to(31) - .5] + OTHERS + [4]))
each("%flsqrt", "double", root, ones(FLONUMS + [4., 2., -4.]))
each("%flfloor", "double", floor, ones(FLONUMS + [2.9, -2.9, -.1, two_to(52) - .5, -two_to(52) + .5]))
each("%flonum", "double", lambda a: a, ones(FLONUMS), use="raw-%flonum")
each("%promised-flonum", "double", lambda a: a, ones(FLONUMS))
each("%any-order", "double", lambda a: a, ones(FLONUMS), use="raw-%any-order")
each("%root?", "test", lambda r, a: r == r, [(root(a), a) for a in FLONUMS])        # r is the root of a: is it a number?
def needed(a, name):
    if flonum(a): return a
    raise Error("%need-flonum", name.parts[0] + ": a complex number where the compiler expected a flonum; import (scheme complex), or use tower --r7rs, to allow this:", a)
each("%need-flonum", "double", needed, pairs(FLONUMS + [1, x], [symbol("sqrt")]))
NO_NAN = [a for a in FLONUMS if a == a]   # which bits a nan has is not said
each("flonum-high", "value", of_type("flonum-high", flonum, "bad argument", lambda a: halves(bits_of(a))[0]), ones(NO_NAN + OTHERS + [3]))
each("flonum-low", "value", of_type("flonum-low", flonum, "bad argument", lambda a: halves(bits_of(a))[1]), ones(NO_NAN + OTHERS + [3]))
def made(high, low):
    if not (fixnum(high) and fixnum(low) and 0 <= high < 2 ** 32 and 0 <= low < 2 ** 32): raise wrong("make-flonum", "bad argument", high, low)
    return double_of(high, low)
each("make-flonum", "double", made, [halves(bits_of(a)) for a in FLONUMS] + [(0, 0xFFFFFFFF), (0xFFFFFFFF, 0), (0x7FF00000, 1), (0x80000000, 0x80000000), (2 ** 32, 0), (0, 2 ** 32), (-1, 0), (0, -1),
                                         (MOST, 0), (0, LEAST), (x, 0), (0, x), (1.5, 0), (0, 1e300)])
block("constants that are flonums", ["(folded"] + ["  (lambda () %s)" % code(a) for a in FLONUMS] + [")"], [(shown(a), shown(a)) for a in FLONUMS])

# ---- Complex numbers. Smith's division (1962) and the magnitude by the larger part, as docs/COMPLEX.md says; so also where these are not the exact result.

def smith(a, b, u, v):
    if abs(u) >= abs(v): r = divided(v, u); return divided(a + b * r, u + v * r)
    r = divided(u, v); return divided(a * r + b, v + u * r)
def magnitude(a, b):
    a, b = abs(a), abs(b)
    if math.isinf(a) or math.isinf(b): return inf
    if a != a or b != b: return nan
    if max(a, b) == 0.: return 0.
    q = min(a, b) / max(a, b); return max(a, b) * math.sqrt(1. + q * q)
PARTS = [0., -0., 1., -2.5, inf, nan, 1e300, 5e-324, 1e-300]
QUOTIENTS = products(pairs([0., 1., -2.5, 1e300], [1., -0., inf]), pairs(PARTS, PARTS))
each("%flcomplex", "value", lambda a, b: Value("complex", a, b), pairs(PARTS, PARTS), use="raw-%flcomplex")
each("%flreal", "double", lambda c: c.parts[0], ones([Value("complex", a, 1.) for a in PARTS]))
each("%flimag", "double", lambda c: c.parts[1], ones([Value("complex", 1., a) for a in PARTS]))
each("%flquotient-real", "double", smith, QUOTIENTS, use="raw-%flquotient-real")
each("%flquotient-imag", "double", lambda a, b, u, v: smith(b, -a, u, v), QUOTIENTS, use="raw-%flquotient-imag")
each("%flmagnitude", "double", magnitude, pairs(FLONUMS, FLONUMS), use="raw-%flmagnitude")

# ---- Characters, strings, vectors

CODES = [0, 1, 97, 127, 128, 255, 256, 0xD7FF, 0xD800, 0xFFFF, 0x10000, 0x10FFFF]
each("char->integer", "value", of_type("char->integer", tagged("char"), "not a character", lambda c: c.parts[0]), ones([char(n) for n in CODES] + [97, 1.5, x, abc, null, True, void]))
each("%char->integer", "value", lambda c: c.parts[0], ones([char(n) for n in CODES]))
each("integer->char", "value", of_type("integer->char", lambda n: fixnum(n) and 0 <= n <= 0x10FFFF, "not the number of a character", char),
     ones(CODES + [-1, 0x110000, 2 ** 32, 2 ** 53, MOST, LEAST, char(97), 97., 1e300, x, null]))
each("%integer->char", "value", char, ones(CODES))

EIGHT = string(b"\x00\x01\x7f\x80\xfe\xffab"); NINE = string(b"123456789")
INDICES = [-1, 0, 1, 2, 3, 7, 8, 9, 2 ** 32, 2 ** 32 + 1, 2 ** 53, 2 ** 58, 2 ** 59, MOST, LEAST, 1., 1e300, x, True, null, char(0)]
INDICES = [i for i in INDICES if not fixnum(i) or fits(i)]
VECTORS = {"string": [string(b""), string(b"a"), EIGHT, NINE], "vector": [vector(), vector(1.5), vector(1, x, 1e300), vector(*range(9))], "doubles": [doubles(), doubles(1.5), doubles(*FLONUMS[:9]), doubles(*FLONUMS[9:])]}
NEW = {"string": [0, 1, 127, 128, 255], "vector": [0, LEAST, 1.5, 1e300, x, False], "doubles": FLONUMS}
BAD = {"string": [-1, 256, 257, MOST, LEAST, 1.5, x, True, 1e300], "vector": [], "doubles": [0, 1, x, True]}
def others(tag): return [v for v in ZOO if not tagged(tag)(v)]
for tag, length, ref, small_ref, element, put, small_put, small_element in (
        ("string", "string-length", "byte-ref", "%byte-ref", "%byte", "byte-set!", "%byte-set!", "%set-byte!"),
        ("vector", "vector-length", "vector-ref", "%vector-ref", "%element", "vector-set!", "%vector-set!", "%set-element!"),
        ("doubles", "f64vector-length", "f64vector-ref", "%f64vector-ref", "%f64-element", "f64vector-set!", "%f64vector-set!", "%set-f64-element!")):
    kind, some = "double" if tag == "doubles" else "value", VECTORS[tag]
    each(length, "value", of_type(length, tagged(tag), "bad argument" if tag == "doubles" else "not a " + tag, lambda v: len(v.parts)), ones(some + others(tag)))
    each("%" + length, "value", lambda v: len(v.parts), ones(some))
    good = sum((pairs([v], range(len(v.parts))) for v in some if v.parts), Cases([]))
    each(ref, kind, reference(ref, tag), pairs(some, INDICES) + pairs(others(tag), [0, 1]))
    each(small_ref, kind, reference(ref, tag), pairs(some, [i for i in INDICES if fixnum(i)]))
    each(element, kind, reference(ref, tag), good)
    right = {"string": lambda n: fixnum(n) and 0 <= n < 256, "vector": lambda n: True, "doubles": flonum}[tag]
    model = assignment(put, tag, right, "bad argument" if tag == "doubles" else "not a byte, for this place")
    some_new = products([(v, i) for v in some[1:3] for i in sorted({0, len(v.parts) - 1})], ones(NEW[tag]))
    some_indices = products(pairs(some, INDICES), [(NEW[tag][0],)])
    each(put, "effect", model, some_new + some_indices + [(v, 0, NEW[tag][0]) for v in others(tag)] + [(v, 0, n) for v in some[1:3] for n in BAD[tag]], use="changed-" + put)
    each(small_put, "effect", model, some_new + products(pairs(some, [i for i in INDICES if fixnum(i)]), [(NEW[tag][0],)]) + [(some[1], 0, n) for n in BAD[tag] if tag == "string" and fixnum(n)], use="changed-" + small_put)
    each(small_element, "effect", model, some_new, use="changed-" + small_element)
    EFFECTS.update({put: 3, small_put: "double" if tag == "doubles" else 3, small_element: "double" if tag == "doubles" else 3})
    if tag == "doubles":                  # whoever wrote %f64vector-store! knows that it is a flonum: it tests the others
        each("%f64vector-store!", "effect", model, some_new + some_indices + [(v, 0, 1.5) for v in others(tag)], use="changed-%f64vector-store!")
        EFFECTS["%f64vector-store!"] = "double"
    # An index that is in the code, or a vector whose type is known
    v = some[2]
    some_i = [i for i in INDICES if not isinstance(i, Value)]
    block(ref + ", the index is a constant", ["(known (lambda (k v) (case k %s)) %d\n  '(%s %s))" % (" ".join("((%d) (%s v %s))" % (k, ref, code(i)) for k, i in enumerate(some_i)), len(some_i), data(v), data(x))],
          [(text(ref, (w, i)), answer(reference(ref, tag), (w, i))) for w in (v, x) for i in some_i])
    test = {"string": "string?", "vector": "vector?", "doubles": "f64vector?"}[tag]
    typed_cases = pairs(some, INDICES) + pairs(others(tag), [0])
    block(ref + ", types known", calls(typed_cases, "(list (cons \"\" (lambda (v i) (if (%s v) (if (fixnum? i) (%s v i) (%s v i)) (%s v i))))" % (test, ref, ref, ref)
                                       + " (cons \"length known\" (lambda (v i) (if (and (%s v) (fixnum? i) (%%fx<= 0 i) (%%fx< i (%s v))) (%s v i) (%s v i)))))" % (test, length, ref, ref)),
          [(text(ref, c), answer(reference(ref, tag), c)) for c in typed_cases])
cover("vector")
block("vector", ["(each (list (cons \"\" (lambda (a b c) (vector a b c))) (cons \"doubles\" (lambda (a b c) (if (flonum? b) (vector a (%fl* b 1.) c) (vector a b c)))) (cons \"in parts\" (lambda (a b c) (list->vector (append (vector->list (vector a)) (vector->list (vector b c)) (vector->list (vector)))))))"]
      + ["  '(%d %s x)" % (i, data(v)) for i, v in enumerate(ZOO)] + [")"], [(text("vector", (i, v, x)), shown(vector(i, v, x))) for i, v in enumerate(ZOO)])

# ---- Symbols, records, cells

def string_hash(s):                     # docs/LANGUAGE.md
    h = 5381
    for b in s: h = (h ^ b) * 0x9E3779B97F4A7C5
    h %= 2 ** 60
    return h ^ h >> 30
NO_SYMBOLS = others("symbol")
bound, unbound = symbol("targets-bound"), symbol("targets-unbound")
definitions.append("(define targets-bound 1e300)")
def value_of(s):
    if s == unbound: raise Error("unbound", "unbound variable:", s)
    return 1e300
each("symbol-value", "value", of_type("symbol-value", tagged("symbol"), "not a symbol", value_of), ones([bound, unbound] + NO_SYMBOLS))
each("symbol-bound?", "test", of_type("symbol-bound?", tagged("symbol"), "not a symbol", lambda s: s == bound), ones([bound, unbound] + NO_SYMBOLS))
each("symbol-name", "value", of_type("symbol-name", tagged("symbol"), "not a symbol", lambda s: string(s.parts[0].encode())), ones([x, bound, symbol("lambda")] + NO_SYMBOLS))
if WORDS: each("symbol-hash", "value", of_type("symbol-hash", tagged("symbol"), "not a symbol", lambda s: string_hash(s.parts[0].encode())), ones([x, bound, symbol("lambda"), symbol("a-long-name-of-a-symbol")] + NO_SYMBOLS))
else: cover("symbol-hash")
def assigned(s, v):
    if not tagged("symbol")(s): raise wrong("set-symbol-value!", "not a symbol", s, v)
    return v
each("set-symbol-value!", "effect", assigned, pairs([symbol("targets-new")], ZOO) + pairs(NO_SYMBOLS, [1]), use="changed-symbol")
each("%set-variable!", "effect", assigned, pairs([symbol("targets-newer")], ZOO), use="changed-variable")

point, spot = Value("point", 1, 2.5), Value("spot", x, 1.5, 1e300)
is_point = lambda v: tagged("point")(v)
each("%record?", "test", is_point, ones(ZOO), use="%record?-point")
block("%record", ["(each (list (cons \"\" (lambda (a b) (%record (%record-word sample 0) a b))))"] + ["  '(%s %s)" % (data(v), data(1e300)) for v in ZOO] + [")"], [(text("%record", (v, 1e300)), shown(Value("point", v, 1e300))) for v in ZOO])
each("%record-ref", "value", lambda r, i: r.parts[i - 1], [(point, 1), (point, 2)])
each("%record-word", "value", lambda r, i: r.parts[i - 1], [(point, 1), (point, 2)])
for op in ("%record-set!", "%set-record-word!"):
    each(op, "effect", lambda r, i, v: replaced(r, i - 1, v), [(point, i, v) for i in (1, 2) for v in ZOO], use="changed-" + op)
    EFFECTS[op] = 3
for op in ("%record-cas!", "%record-word-cas!"):
    each(op, "once", lambda r, i, old, new: vector(old == r.parts[i - 1], new if old == r.parts[i - 1] else r.parts[i - 1]),
         products(pairs([Value("point", p, 7) for p in (0, 1, x, null, LEAST)], [1, 2]), pairs([0, 1, 7, x, null, LEAST], [0, 1.5, 1e300])), use="changed-" + op)
cover("%record", "%record-with-flonums", "%record-ref-flonum", "%record-set-flonum!")
SIZES = pairs(FLONUMS, FEW_FLONUMS)
block("raw doubles in records", calls(SIZES, "(list (cons \"\" (lambda (a b) (make-spot 'x (%promised-flonum a) (%promised-flonum b))))"
                                      " (cons \"set\" (lambda (a b) (let ((s (make-spot 'x (%promised-flonum b) (%promised-flonum a)))) (set-spot-at! s (%promised-flonum a)) (set-spot-size! s (%promised-flonum b)) s))))"),
      [(text("make-spot", p), shown(Value("spot", x, *p))) for p in SIZES])
each("spot-at", "double", lambda s: s.parts[1], ones([Value("spot", x, a, 1.) for a in FLONUMS]))
each("spot-size", "double", lambda s: s.parts[2], ones([Value("spot", x, 1., a) for a in FLONUMS]))
cover("cell", "cell-ref", "cell-set!")   # variables that a closure has captured, and that are assigned
definitions.append("(define (with-cell a) (let ((v a)) (cons (lambda () v) (lambda (b) (set! v b)))))\n(define (with-double-cell a) (let ((v (%promised-flonum a))) (cons (lambda () v) (lambda (b) (set! v (%promised-flonum b))))))")
block("cells", ["(each (list (cons \"\" (lambda (a b) (let* ((c (with-cell a)) (before ((car c)))) ((cdr c) b) (vector before ((car c)))))))"] + ["  '(%s %s)" % (data(a), data(b)) for a, b in zip(ZOO, ZOO[1:])] + [")"],
      [("a cell with %s, then %s" % (shown(a), shown(b)), shown(vector(a, b))) for a, b in zip(ZOO, ZOO[1:])])
block("cells with flonums", ["(cross (list (cons \"\" (lambda (a b) (let* ((c (with-double-cell a)) (before ((car c)))) ((cdr c) b) (vector before ((car c)))))))\n '(%s) '(%s))" % (" ".join(map(data, FLONUMS)), " ".join(map(data, FEW_FLONUMS)))],
      [("a cell with %s, then %s" % (shown(a), shown(b)), shown(vector(a, b))) for a in FLONUMS for b in FEW_FLONUMS])
also = {"spot-at", "spot-size", "cell", "cell-ref", "cell-set!"}

definitions.append("(define sample (make-point 1 2))\n(define (%record?-point r) (%record? r (%record-word sample 0)))")
macros += ["(define-macro (changed-%s v . l) `(begin (%s ,v ,@l) ,v))" % (op, op) for op in EFFECTS if EFFECTS[op] != "double"]
macros += ["(define-macro (changed-%s v i x) `(begin (%s ,v ,i (%%promised-flonum ,x)) ,v))" % (op, op) for op in EFFECTS if EFFECTS[op] == "double"]
macros += ["(define-macro (raw-%s . l) `(%s ,@(map (lambda (x) `(%%promised-flonum ,x)) l)))" % (op, op) for op in ("%flonum", "%any-order", "%flcomplex", "%flquotient-real", "%flquotient-imag", "%flmagnitude")]
macros += ["(define-macro (fixnums-%s a b) `(if (and (fixnum? ,a) (fixnum? ,b)) (%s ,a ,b) 'no-fixnums))" % (op, op) for op in ("%fx-sum-fits?", "%fx-difference-fits?", "%fx-product-fits?")]     # or they become others
macros += ["(define-macro (changed-digit b i n) `(begin (%digit-set! ,b ,i ,n) (%digit-ref ,b ,i)))",
                "(define-macro (changed-symbol s v) `(begin (set-symbol-value! ,s ,v) (symbol-value ,s)))", "(define-macro (changed-variable s v) `(begin (%set-variable! ,s ,v) (symbol-value ,s)))",
                "(define-macro (changed-%record-cas! r i old new) `(let ((done (%record-cas! ,r ,i ,old ,new))) (vector done (%record-ref ,r ,i))))",
                "(define-macro (changed-%record-word-cas! r i old new) `(let ((done (if (%record-word-cas! ,r ,i ,old ,new) #t #f))) (vector done (%record-word ,r ,i))))"]

# ---- What the runtime provides, and is no matter of files, time or threads

def natural(n): return fixnum(n) and n >= 0
def made_vector(n, fill):
    if not natural(n): raise wrong("make-vector", "bad argument", n, fill)
    return vector(*[fill] * n)
each("make-vector", "value", made_vector, pairs([0, 1, 3], [0, 1.5, 1e300, x]) + pairs([-1, LEAST, 1.5, x], [0]))
def made_doubles(n, fill):
    if not natural(n) or not flonum(fill): raise wrong("make-f64vector", "bad argument", n, fill)
    return doubles(*[fill] * n)
each("make-f64vector", "value", made_doubles, pairs([0, 1, 3], FLONUMS) + pairs([-1, LEAST, 1.5, x], [0.]) + pairs([1], [1, x]))
def made_string(n, fill):
    if not natural(n) or not (fixnum(fill) and 0 <= fill < 256): raise wrong("make-string", "bad argument", n, fill)
    return string([fill] * n)
each("make-string", "value", made_string, pairs([0, 1, 7, 8, 9], [0, 97, 255]) + pairs([-1, LEAST, 1.5, x], [0]) + pairs([1], [-1, 256, x]))
def part(s, a, b):
    if not (tagged("string")(s)): raise wrong("substring", "not a string", s)
    if not (fixnum(a) and fixnum(b) and 0 <= a <= b <= len(s.parts)): raise wrong("substring", "index out of range", s, pair(a, pair(b, null)))
    return string(s.parts[a:b])
each("substring", "value", part, [(s, a, b) for s in (string(b""), EIGHT, NINE) for a in (-1, 0, 1, 7, 8, 9, x) for b in (-1, 0, 1, 8, 9, 10, x)] + [(vector(1), 0, 0), (x, 0, 1)])
def appended(a, b):
    for s in (a, b):
        if not tagged("string")(s): raise wrong("string-append", "not a string", s)
    return string(a.parts + b.parts)
each("%string-append", "value", appended, pairs(VECTORS["string"] + [x, 1, vector(1)], VECTORS["string"] + [x, 1.5, null]))
each("string->symbol", "value", of_type("string->symbol", tagged("string"), "bad argument", lambda s: symbol(bytes(s.parts).decode())), ones([string(b"x"), string(b"a b"), NINE, x, 1]))
each("make-symbol", "value", of_type("make-symbol", tagged("string"), "bad argument", lambda s: symbol(bytes(s.parts).decode())), ones([string(b"x"), NINE, x, 1]))
each("%substring->symbol", "value", lambda s, a, b: symbol(bytes(s.parts[a:b]).decode()), [(NINE, 0, 9), (NINE, 1, 1), (NINE, 1, 3), (NINE, 8, 9)])

exec(open(os.path.join(here, "words.py")).read())

# ---- Not here, and why

excused = {}
for reason, names in {
    "only src/leaves.scm makes these, for the C back end": "%leaf %leaf! %stopped?",
    "marks for the compiler, which do nothing": "%blame! %note-caller! %line %unchecked %inlining %uninterrupted",
    "objects that are only themselves, one for each number: src/r7rs-compile.scm, tests/gambit-mode": "%special? %special %special-number",
    "checks of types and indexes that the compiler makes: src/kinds.scm": "%vector-index? %bytes-index?",
    "Gerbil's threads and symbols, and the host of WebAssembly: tests/gerbil, tests/wasm/host.scm": "%interned-symbol %gambit-heartbeat! %gambit-beat %javascript",
    "file times: tests/wasm/files.scm": "%set-file-times",
    "the state of a thread, and what keeps others out: tests/threads, tests/lib/test-errors.scm": "%dynamic %set-dynamic! %dynamic-binding %thread %set-thread! %hold! %let-go! %in-order!",
    "control: tests/compiler/calls.scm, tests/lib, tests/threads": "apply call/cc %call/cc-or %exit-to %call-at",
    "threads: tests/threads": "%suspend %schedule %poke %ready! %yield %sleep-until %cancel-sleep %wait-for-fd %cancel-wait-for-fd %core-count %rank! %ready?",
    "files, time and other programs: tests/lib, tests/wasm/files.scm, tests/r7rs": "%read %write %open %close %error-text %exit %clock %deadline %passed? %any-of %terminal? %edit-terminal %load-module %run-command %temporary-directory"
        " %remove-directory command-line %on-signal %replay %change-files %file-status %open-directory %next-entry %real-path %start-program %wait-for-program %wall-clock %gc-count %usage",
    "for debuggers: tests/debug": "%stack-frame %closure-parts",
    "helpers of the library with a contract of their own: tests/lib, tests/numbers": "%make-record %short-subtext %short-append %make-digits %new-digits"}.items():
    for name in names.split(): excused[name] = reason
