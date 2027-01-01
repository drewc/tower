#!/usr/bin/env python3
"""Reference data for test-numbers.scm, from Python's correctly rounded
conversions and the C library's elementary functions.

    gen-numbers.py COUNT > file

Each line is one of
    p HIGH LOW TEXT       TEXT is the shortest representation, in our format
    r HIGH LOW TEXT       TEXT, some decimal number, must read as this flonum
    f NAME XH XL RH RL    RH RL is the result of function NAME on XH XL
with flonums given as two 32-bit halves in decimal.
"""
import math, random, struct, sys
from decimal import Decimal, getcontext

getcontext().prec = 1200
random.seed(20261224)
count = int(sys.argv[1])

def halves(x):
    return "%d %d" % struct.unpack(">II", struct.pack(">d", x))

def from_bits(n):
    return struct.unpack(">d", struct.pack(">Q", n))[0]

def to_bits(x):
    return struct.unpack(">Q", struct.pack(">d", x))[0]

def our_format(x):
    sign, digits, exponent = Decimal(repr(x)).normalize().as_tuple()
    s = "".join(map(str, digits))
    point = len(s) + exponent
    if x == 0: text = "0.0"
    elif 0 < point <= 21:
        text = s + "0" * (point - len(s)) + ".0" if len(s) <= point else s[:point] + "." + s[point:]
    elif -6 < point <= 0: text = "0." + "0" * -point + s
    else: text = s[0] + "." + (s[1:] or "0") + "e%d" % (point - 1)
    return ("-" if sign else "") + text

def random_double():
    kind = random.randrange(8)
    if kind == 0: x = random.randrange(10**random.randrange(1, 18)) / 10**random.randrange(0, 22)
    elif kind == 1: x = from_bits(random.randrange(2**random.randrange(1, 53)))       # subnormal
    elif kind == 2: x = random.random()
    elif kind == 3: x = float(random.randrange(2**random.randrange(1, 64)))
    elif kind == 4: x = float("%de%d" % (random.randrange(1000), random.randrange(-330, 306)))
    else:
        x = from_bits(random.randrange(2**63))
        if not math.isfinite(x): return random_double()
    return -x if random.randrange(4) == 0 else x

numbers = [0.0, -0.0, 1.0, 1.7976931348623157e308, 5e-324, 2.2250738585072014e-308, 2.225073858507201e-308,
           9007199254740991.0, 9007199254740992.0, 9007199254740994.0, 1e21, 1e22, 1e23, 123456789012345680000.0]
numbers += [2.0**n for n in range(-1074, 1024)] + [float("1e%d" % n) for n in range(-323, 309)]
numbers += [math.nextafter(2.0**n, d) for n in range(-1022, 1024, 7) for d in (0, math.inf)]
numbers += [random_double() for _ in range(count)]

for x in numbers:
    print("p", halves(x), our_format(x))

# Reading: long expansions, and the exact middle between two flonums, where ties
# go to even; then the same, disturbed far behind.
for x in random.sample(numbers, min(len(numbers), count // 4)):
    if x == 0 or abs(x) >= 1.7e308: continue
    print("r", halves(x), "%.*e" % (random.choice([16, 17, 18, 25, 60]), x))
    x = abs(x)
    y = from_bits(to_bits(x) + 1)
    middle = (Decimal(x) + Decimal(y)) / 2
    even = x if to_bits(x) % 2 == 0 else y
    text = "{:e}".format(middle)
    mantissa, exponent = text.split("e")
    if "." not in mantissa: mantissa += ".0"
    print("r", halves(even), text)
    print("r", halves(y), mantissa + "0000001e" + exponent)
    print("r", halves(x), "{:e}".format(middle * (1 - Decimal(10) ** -(len(mantissa) + 5))))
for text in ["1e309", "1e400", "1e99999999999999999999", "1.7976931348623159e308", "1e-324", "1e-400",
             "1e-99999999999999999999", "2.4703282292062328e-324", "2.4703282292062327e-324", "0e999", "0.0e-999",
             "1.7976931348623158e308", "100000000000000000000000000000000000000000e-41", ".5", "5.", "+.5e+1", "1E5",
             "0." + "0" * 400 + "1e401", "1" + "0" * 400 + ".0e-400"]:
    print("r", halves(float(text)), text)

functions = {
    "exp": (math.exp, lambda: random.uniform(-745, 709.7) if random.random() < .5 else random.uniform(-2, 2)),
    "log": (math.log, lambda: random.uniform(.5, 2) if random.random() < .3 else abs(random_double()) or 1.0),
    "sin": (math.sin, lambda: random.uniform(-7, 7) if random.random() < .7 else random.uniform(-1e5, 1e5)),
    "cos": (math.cos, lambda: random.uniform(-7, 7) if random.random() < .7 else random.uniform(-1e5, 1e5)),
    "atan": (math.atan, lambda: random.uniform(-4, 4) if random.random() < .7 else random_double()),
}
for name, (f, argument) in functions.items():
    for _ in range(count // 4):
        x = argument()
        print("f", name, halves(x), halves(f(x)))
