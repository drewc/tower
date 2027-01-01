#!/usr/bin/env python3
"""Where the numbers in lib/elementary.scm and tests/numbers/elementary.scm come from. Python's standard library is enough.

    elementary.py              do the tables in lib/elementary.scm, and the file of tests, have what this computes? Status 1 if not.
    elementary.py tables       print the tables, as they stand in lib/elementary.scm
    elementary.py constants    print the constants of the argument reductions
    elementary.py bounds       what the series leave out, relative to the result, and the largest reduced arguments
    elementary.py tests        write tests/numbers/elementary.scm

True values are computed with decimal numbers of 45 digits, and more where digits cancel, and rounded once."""
import decimal, math, os, random, struct, sys
from decimal import Decimal as D
from fractions import Fraction

here = os.path.dirname(os.path.abspath(__file__))
library, tests = here + '/../../lib/elementary.scm', here + '/elementary.scm'
decimal.setcontext(decimal.Context(prec=45, Emax=10**6, Emin=-10**6))
inf, nan = math.inf, math.nan

def digits(n): return decimal.localcontext(decimal.Context(prec=n, Emax=10**6, Emin=-10**6))

# ---- True values

def machin(n):                          # pi with n digits
    with digits(n + 10):
        def arccot(x):
            t = s = D(1) / x; k = 1
            while abs(t / k) > D(10)**-(n + 8):
                t /= -x * x; k += 2; s += t / k
            return s
        return 16 * arccot(D(5)) - 4 * arccot(D(239))
PI = machin(430)                        # the largest flonums have 309 digits before the point

def reduced(x):                         # x = k pi/2 + r -> k modulo 4, r
    with digits(420):
        k = (D(x) / (PI / 2)).to_integral_value(decimal.ROUND_HALF_EVEN)
        return int(k) % 4, D(x) - k * (PI / 2)

def alternating(r, first, n):           # first (1 - r^2/((n+1)(n+2)) + ...): sin r from r and 1, cos r from 1 and 0
    r = +r; s = t = +first
    while True:
        t = -t * r * r / ((n + 1) * (n + 2)); n += 2
        if s + t == s: return s
        s += t

def sine_and_cosine(x):
    k, r = reduced(x)
    s, c = alternating(r, r, 1), alternating(r, D(1), 0)
    return [(s, c), (c, -s), (-s, -c), (-c, s)][k]

def arctan(t):                          # t: a decimal number
    with digits(50):
        a = abs(t); large = a > 1; n = 0
        if large: a = 1 / a
        while a > D('0.1'): a = a / (1 + (1 + a * a).sqrt()); n += 1
        s = p = a; k = 1
        while True:
            p *= -a * a; k += 2
            if s + p / k == s: break
            s += p / k
        s *= 2**n
        if large: s = PI / 2 - s
        return -s if t < 0 else s

def angle(y, x):                        # of the point (x, y); decimal numbers
    if x == 0: return PI / 2 if y > 0 else -PI / 2
    if y == 0: return D(0) if x > 0 else +PI
    a = arctan(y / x)
    return a if x > 0 else a + PI if y > 0 else a - PI

def power(a, b):                        # as C's pow for special cases; b: a flonum, or an integer that is exact
    if a == 1 or b == 0: return 1.
    if math.isnan(a) or math.isnan(b): return nan
    if isinstance(b, int) and (a == 0 or math.isinf(a)): b = math.copysign(3 if b % 2 else 2, b)            # as odd, and a flonum
    if a == 0 or math.isinf(a) or math.isinf(b):
        try: return math.pow(a, b)
        except ZeroDivisionError: return inf
        except ValueError: return -inf if b % 2 == 1 and math.copysign(1, a) < 0 else inf
    whole = b == math.floor(b)
    if a < 0 and not whole: return nan
    if whole and abs(b) <= 1100:
        try: return float(Fraction(a)**int(b))
        except OverflowError: return -inf if a < 0 and b % 2 == 1 else inf
    with digits(80): l = D(abs(a)).ln() * D(b)
    v = inf if l > 710 else 0. if l < -750 else float(l.exp())
    return -v if a < 0 and b % 2 == 1 else v

def value(f, *exact):
    if f in ('log', 'sqrt') and isinstance(exact[0], (int, Fraction)) and exact[0] > 0:       # rounded from the exact number
        q = Fraction(exact[0])
        with digits(80):
            d = D(q.numerator) / q.denominator
            return float(d.ln() if f == 'log' else d.sqrt())
    if f == 'expt' and isinstance(exact[1], int): return power(float(exact[0]), exact[1])
    x = [float(a) for a in exact]; a = x[0]
    if f == 'expt': return power(*x)
    if any(map(math.isnan, x)): return nan
    if f == 'exp': return inf if a > 710 else 0. if a < -750 else float(D(a).exp())
    if f == 'log': return inf if a == inf else float(D(a).ln())
    if f == 'sqrt': return float(D(a).sqrt())
    if f in ('sin', 'cos', 'tan'):
        if a == 0: return 1. if f == 'cos' else a
        s, c = sine_and_cosine(a)
        return float({'sin': s, 'cos': c, 'tan': s / c}[f])
    if f == 'atan': return a if a == 0 else math.copysign(math.pi / 2, a) if math.isinf(a) else float(arctan(D(a)))
    if f == 'atan2':
        if 0 in x or inf in map(abs, x): return math.atan2(*x)       # a multiple of pi/4
        return float(angle(D(a), D(x[1])))
    if a == 0: return a if f == 'asin' else math.pi / 2
    with digits(800): leg = ((1 - D(a)) * (1 + D(a))).sqrt()
    return float(angle(D(a), leg) if f == 'asin' else angle(leg, D(a)))

# ---- Tables and constants

def pair(x): h = float(x); return [h, float(x - D(h))]               # the sum of two flonums next to x

def pieces(x, bits, n):                 # x as n flonums of so many bits, and the rest
    out = []
    for i in range(n):
        unit = D(2)**(math.frexp(float(x))[1] - bits)
        p = (x / unit).to_integral_value(decimal.ROUND_FLOOR) * unit
        out.append(float(p)); x -= p
    return out + [float(x)]

def literal(x):
    if not isinstance(x, float): return str(x)
    return '+nan.0' if x != x else '+inf.0' if x == inf else '-inf.0' if x == -inf else repr(x)

def filled(items, width):               # lines
    lines = []; line = ''
    for s in items:
        if line and len(line) + len(s) > width: lines.append(line); line = ''
        line += ' ' + s if line else s
    return lines + [line]

def factors():                          # about 256/j, with 13 bits
    return [round(256 / j * 4096) / 4096 for j in range(181, 363)]

def tables():
    with digits(80):
        ln2 = D(2).ln()
        exps = [v for j in range(64) for v in pair((ln2 * j / 64).exp())]
        logs = [v for c in factors() for v in [c] + pair(-D(c).ln())]
        circle = [v for j in range(51) for x in [D(j) / 64] for v in pair(alternating(x, x, 1)) + pair(alternating(x, D(1), 0))]
    arcs = [v for j in range(65) for v in pair(arctan(D(j) / 64))]
    with digits(420):
        x = 2 / PI; chunks = []
        for i in range(54): x *= 2**24; chunks.append(int(x)); x -= int(x)
    return {'%exp-table': exps, '%log-table': logs, '%sincos-table': circle, '%atan-table': arcs, '%2/pi': chunks}

def table_text(name, l): return "(define %s\n  '#(%s))" % (name, '\n    '.join(filled(['0.' if x == 0 else literal(x) for x in l], 112)))

def tables_in(text):                    # those in lib/elementary.scm
    out = {}
    for name in ('%exp-table', '%log-table', '%sincos-table', '%atan-table', '%2/pi'):
        start = text.index("'#(", text.index('(define %s\n' % name)) + 3
        l = text[start:text.index(')', start)].split()
        out[name] = [int(x) if name == '%2/pi' else float(x) for x in l]
    return out

def constants():
    with digits(80):
        ln2 = D(2).ln(); half_pi = +PI / 2
        return [('ln2/64, 33 bits twice and the rest', pieces(ln2 / 64, 33, 2)), ('64/ln2', [float(64 / ln2)]),
                ('ln2, 42 bits and the rest', pieces(ln2, 42, 1)),
                ('pi/2, 33 bits three times and the rest', pieces(half_pi, 33, 3)), ('2/pi', [float(1 / half_pi)]),
                ('pi/2, two flonums', pair(half_pi)), ('pi, two flonums', pair(+PI))]

def bounds():
    log2 = lambda x: '2^%.1f' % math.log2(x)
    r = math.log(2) / 128
    print('exp:  |r| <= %s, left out r^8/8! = %s' % (log2(r), log2(r**8 / math.factorial(8))))
    # m is up to 1/512 from j/256; the ends of the range of m are sqrt(1/2) and sqrt(2)
    r = max(abs(m * c - 1) for j, c in zip(range(181, 363), factors())
            for m in (max((j - .5) / 256, math.sqrt(.5)), min((j + .5) / 256, math.sqrt(2))))
    print('log:  |r| <= %s, left out r^11/11, relative to r %s' % (log2(r), log2(r**10 / 11)))
    d = 1 / 128
    print('sin:  |d| <= %s, left out d^11/11!, relative to d %s' % (log2(d), log2(d**10 / math.factorial(11))))
    print('cos:  the same d, left out d^10/10! = %s' % log2(d**10 / math.factorial(10)))
    print('atan: |u| <= %s, left out u^13/13, relative to u %s' % (log2(d), log2(d**12 / 13)))

# ---- Arguments for the tests: hard ones, then random ones, always the same

R = random.Random()
def u(a, b): return R.uniform(a, b)
def scaled(a, b): return math.ldexp(u(1, 2), R.randint(a, b)) * R.choice((1, -1))
def any_flonum():
    while True:
        x = struct.unpack('<d', R.getrandbits(64).to_bytes(8, 'little'))[0]
        if math.isfinite(x): return x
def near(x, n):
    for _ in range(R.randint(0, n)): x = math.nextafter(x, R.choice((inf, -inf)))
    return x
def exact():
    return R.choice((lambda: R.randint(-1000, 1000), lambda: Fraction(R.randint(-10**6, 10**6), R.randint(1, 10**6)), lambda: R.randint(-10**25, 10**25)))()
def pick(*l): return R.choice(l)()
def arguments(f):
    if f == 'exp': return (pick(lambda: u(-1, 1), lambda: u(-20, 20), lambda: u(-745.2, 709.8), lambda: scaled(-60, 0), lambda: u(-745.2, -707),
                                lambda: scaled(-1074, 9), exact),)
    if f == 'log': return (pick(lambda: abs(any_flonum()), lambda: u(0.5, 2), lambda: 1 + scaled(-40, -3), lambda: near(1.0, 2000), lambda: u(0, 100),
                                lambda: math.ldexp(u(0, 1), -1022), lambda: abs(exact()) + 1),)
    if f in ('sin', 'cos', 'tan'):
        return (pick(lambda: u(-4, 4), lambda: u(-100, 100), lambda: near(pi / 2 * R.randint(-10**R.randint(0, 7), 10**R.randint(0, 7)), 20),
                     lambda: scaled(-40, 20), lambda: scaled(20, 1023), lambda: u(-1e6, 1e6), exact),)
    if f == 'atan': return (pick(lambda: u(-2, 2), lambda: u(-100, 100), lambda: scaled(-60, 60), any_flonum, exact),)
    if f in ('asin', 'acos'):
        return (pick(lambda: u(-1, 1), lambda: scaled(-60, -1), lambda: R.choice((1, -1)) * (1 - abs(scaled(-52, -2))),
                     lambda: near(R.choice((.5, -.5, 1.0, -1.0)), 30), lambda: Fraction(R.randint(-10**6, 10**6), 10**6)),)
    if f == 'sqrt': return (pick(lambda: abs(any_flonum()), lambda: u(0, 100), lambda: abs(exact())),)
    if f == 'atan2':
        return pick(lambda: (u(-10, 10), u(-10, 10)), lambda: (any_flonum(), any_flonum()), lambda: (scaled(-10, 10), scaled(-10, 10)),
                    lambda: (scaled(-1074, -1000), scaled(-1074, -1000)), lambda: (scaled(990, 1023), scaled(990, 1023)),
                    lambda: (exact(), exact()), lambda: (scaled(-80, 80), u(-2, 2)))
    return pick(lambda: (u(0, 10), u(-10, 10)), lambda: (abs(any_flonum()), u(-2, 2)), lambda: (u(0, 2), u(-1000, 1000)),
                lambda: (1 + scaled(-30, -5), scaled(10, 40)), lambda: (10.0, float(R.randint(-323, 308))),
                lambda: (scaled(-20, 20), float(R.randint(-60, 60))), lambda: (u(0, 100), u(-150, 150)), lambda: (2.0, u(-1080, 1025)),
                lambda: (abs(exact()) + 1, R.choice((.5, u(-3, 3), Fraction(1, 3)))))

pi = math.pi; big = 6381956970095103. * 2.**797                     # the flonum next to a multiple of pi/2
hard = {
    'exp': [1., -1., 0.5, 2.**-54, -2.**-54, 709.782712893384, 709.7827128933841, 710., -708.3964185322641, -708.6993787303297,
            -744.4400719213812, -745.1332191019411, -745.14, inf, -inf],
    'log': [2., 10., math.nextafter(1, 0), math.nextafter(1, 2), 0.999, 1.001, 5e-324, 2.225073858507201e-308, 1.7976931348623157e308, inf,
            1.4142135623730951, Fraction(1000001, 1000000), Fraction(1, 10**400), 10**400, Fraction(439271, 439245), 9007199254740993],
    'sin': [2.5, pi, pi/2, pi/4, 3*pi/2, 100*pi, 1457.698991265664, 45.553093477052, 1e22, 1e300, 1.7976931348623157e308, big, -big, 2.**20,
            2.**20 - .5, 823549.6, 5e-324, -1e-300, 355., 104348.],
    'asin': [1., -1., 0.5, -0.5, math.nextafter(1, 0), -math.nextafter(1, 0), 2.**-27, 1e-300, 0.7071067811865476],
    'atan': [1., -1., inf, -inf, 1e300, 1e-300, 5e-324, 0.4375, 2.4375, 2.**60, 2.**-60],
    'sqrt': [2., 5e-324, 1.7976931348623157e308, Fraction(243969, 240076), Fraction(10, 3), Fraction(2, 9), 10**41, 10**40 + 1,
             Fraction(1, 10**300 + 7), 2**107 + 1],
    'atan2': [(1., 1.), (-1., -1.), (1., -1.), (3., 4.), (1e-322, 3.52022e-318), (5e-324, 5e-324), (1.7e308, 1.7e308), (1e300, -1e-300),
              (1e-300, -1e300), (inf, inf), (-inf, -inf), (1., inf), (-1., -inf), (inf, 1.), (0., -1.), (-0., -1.), (-0., 1.), (1., 0.), (-1., -0.)],
    'expt': [(2., .5), (1.1, 10.), (10., 23.), (10., -309.), (10., 304.), (2., -1074.), (2., 1023.), (2., 1024.), (2., -1075.), (0., -1.),
             (-0., -1.), (-0., 3.), (-8., 2.), (-3., 3.), (-2., -3.), (1.5, -40.), (1.5, 41.), (1.0000000000000002, 1e18),
             (.9999999999999999, -1e18), (inf, -2.), (-inf, 3.), (.5, inf), (2., -inf), (1., nan), (nan, 0.)],
}
hard['cos'] = hard['tan'] = hard['sin']; hard['acos'] = hard['asin']

def later():                            # what a review has found: logarithms of integers of thousands of bits, small powers, exponents beyond 2^53
    global R
    R = random.Random(2000)
    small = [u(-9, 9) for _ in range(12)] + [scaled(-90, 90) for _ in range(12)] + [scaled(-1000, 1000) for _ in range(6)]
    return {'log': [(R.getrandbits(n) | 1 << n,) for n in (1100, 2046, 2047, 2048, 2049, 3000, 3000, 3000, 3001, 3002, 5000, 10000) for _ in range(3)]
                   + [(Fraction(1, R.getrandbits(n) | 1 << n),) for n in (2049, 3000, 3000, 5000)],
            'expt': [(x, n) for x in small for n in (2, 3, -3, 3., 2., 5., -1., 7)]
                    + [(x * 2.**e, s * n) for n, e in ((40, 18), (41, 5), (128, 5), (129, 1), (200, -2), (255, 1), (255, 3), (256, 1)) for s in (1, -1) for x in [R.uniform(1, 2) for _ in range(4)]]
                    + [(math.nextafter(1, d) if k == 0 else 1 + R.choice((1, -1)) * R.randint(1, 400) * 2.**-52, R.choice((1, -1)) * R.randint(2**53, 2**60 - 1))
                       for d in (0, 2) for k in range(20)]
                    + [(-1 - 2.**-52, 2**53 + 1), (-1 - 2.**-52, -2**60 + 1), (1 + 2.**-52, -2**60), (2., 2**59 + 1), (.5, 2**59 + 1), (0., 2**55 + 1), (-inf, 2**55 + 1)]}

def cases(f, seed):
    global R
    R = random.Random(seed)
    l = [a if isinstance(a, tuple) else (a,) for a in hard[f]]; n = 0
    while n < 300:
        a = arguments(f)
        if f in ('asin', 'acos') and abs(a[0]) > 1 or any(isinstance(x, int) and x in (0, 1) for x in a): continue
        l.append(a); n += 1
    return l + later().get(f, [])

def test_text():
    out = [''';; exp, log, the trigonometric functions and expt of flonums, and of exact numbers: the results are the flonums next
;; to the true values, computed with Python's decimal numbers to 45 digits or more. Arguments where the functions are
;; hard (near multiples of pi/2 and 1, huge, subnormal), and random ones. Written by elementary.py.
(exact-numbers)
(include "../lib/check.scm")

;; rows: (result argument ...)
(define (compare name f rows)
  (for-each (lambda (row)
              (let ((got (apply f (cdr row))))
                (if (not (eqv? got (car row)))
                    (begin (print "wrong: " name " " (cdr row) " " got " " (car row)) (check got (car row))))))
            rows))
''']
    for i, f in enumerate(['exp', 'log', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'atan2', 'sqrt', 'expt']):
        rows = ['(%s %s)' % (literal(value(f, *a)), ' '.join(map(literal, a))) for a in cases(f, 1000 + i)]
        out.append("\n(compare '%s %s\n  '(%s))\n" % (f, 'atan' if f == 'atan2' else f, '\n    '.join(filled(rows, 112))))
    return ''.join(out) + '''
;; The signs of zeros, and what is no number
(check (list (sin -0.) (tan -0.) (atan -0.) (asin -0.) (exp -0.) (sqrt -0.) (atan -0. 1.)) '(-0. -0. -0. -0. 1. -0. -0.))
(check (map (lambda (x) (= x x)) (list (exp +nan.0) (sin +inf.0) (cos -inf.0) (tan +inf.0) (log +nan.0) (atan +nan.0 1.))) '(#f #f #f #f #f #f))
(check (list (exp 0) (log 1) (sin 0) (cos 0) (tan 0) (asin 0) (acos 1) (atan 0) (atan 0 1) (sqrt 16) (sqrt 1/4) (expt 2 -2))
      '(1 0 0 1 0 0 0 0 0 4 1/2 1/4))
(finish)
'''

def main():
    what = sys.argv[1] if len(sys.argv) > 1 else 'check'
    if what == 'tables': print('\n'.join(table_text(*t) for t in tables().items()))
    elif what == 'constants':
        for name, l in constants(): print(name + ':', *map(literal, l))
    elif what == 'bounds': bounds()
    elif what == 'tests': open(tests, 'w').write(test_text())
    elif what == 'check':
        text = open(library).read(); there = tables_in(text); wrong = [name for name, l in tables().items() if l != there[name]]
        wrong += [literal(abs(x)) for _, l in constants() for x in l if literal(abs(x)) not in text]
        if open(tests).read() != test_text(): wrong.append('tests/numbers/elementary.scm')
        if wrong: sys.exit('not what is computed: ' + ', '.join(wrong))
        print('elementary functions: tables, constants and the wanted results are what tests/numbers/elementary.py computes')
    else: sys.exit(__doc__)
main()
