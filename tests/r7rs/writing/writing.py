#!/usr/bin/env python3
"""Do `write', `display' and `number->string' show what they should? Random data, whose text we know.

    writing.py program seed count

program is writing.scm, compiled. count: the number of data of each kind: flonums, and any data. For flonums, Python's repr
has the shortest digits that read back as the same number, and of these the closest; that is what R7RS programs expect, too.
"""
import math, os, random, re, struct, subprocess, sys, tempfile

program, seed, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
R = random.Random(seed)

def flonum_text(x):                     # the layout of lib/numbers.scm
    if x != x: return '+nan.0'
    if math.isinf(x): return '+inf.0' if x > 0 else '-inf.0'
    sign = '-' if math.copysign(1, x) < 0 else ''
    if x == 0: return sign + '0.0'
    digits, e = f'{x!r}'.lstrip('-').lower(), 0
    if 'e' in digits: digits, e = digits.split('e')[0], int(digits.split('e')[1])
    whole, _, part = digits.partition('.')
    digits, e = whole + part, e - len(part)
    digits = digits.lstrip('0')
    e += len(digits) - len(digits.rstrip('0')); digits = digits.rstrip('0')
    point = len(digits) + e             # 0.digits * 10^point
    if 0 < point <= 21: s = digits + '0' * e + '.0' if e >= 0 else digits[:point] + '.' + digits[point:]
    elif -6 < point <= 0: s = '0.' + '0' * -point + digits
    else: s = digits[0] + '.' + (digits[1:] or '0') + f'e{point - 1}'
    return sign + s

def flonum():
    k = R.randrange(10)
    if k < 4: x = struct.unpack('<d', struct.pack('<Q', R.getrandbits(64)))[0]
    elif k == 4: x = 2. ** R.randrange(-1074, 1024)
    elif k == 5: x = float(f'1e{R.randrange(-323, 309)}')
    elif k == 6: x = float(f'{R.randrange(1, 10 ** R.randrange(1, 18))}e{R.randrange(-30, 30)}')
    elif k == 7: x = float(R.randrange(1 << R.randrange(1, 64)))
    elif k == 8: x = R.randrange(1, 1 << R.randrange(1, 52)) * 5e-324
    else: x = R.uniform(-1000, 1000)
    if x == x and R.random() < .3: x = math.nextafter(x, R.choice([-math.inf, math.inf]))
    return -x if R.random() < .3 else x

# Each of these returns how to give it to the program, and what write and display show.
hexadecimal = lambda s: ''.join(c if c.isalnum() and ord(c) < 128 else f'\\x{ord(c):x};' for c in s)
SHORT = {'\a': '\\a', '\b': '\\b', '\t': '\\t', '\n': '\\n', '\r': '\\r', '\\': '\\\\'}
def quoted(s, mark):
    return mark + ''.join('\\' + mark if c == mark else SHORT.get(c) or (f'\\x{ord(c):x};' if ord(c) < 32 or ord(c) == 127 else c) for c in s) + mark
def characters():
    alphabet = R.choice(['abc xyz', 'abc xyz()\'"\\|;#', 'aé\xff\x80', 'aλ日😀"\\', 'ab' + ''.join(map(chr, range(32))) + '\x7f"\\|'])
    return ''.join(R.choice(alphabet) for _ in range(R.choice([0, 1, 2, 5, 20, 100, 1000, 6000] if R.random() < .1 else [0, 1, 2, 5, 20])))
def string():
    s = characters(); return f'"{hexadecimal(s)}"', quoted(s, '"'), s
NUMBERS = ['1', '-1', '+1', '1/2', '1.5', '.5', '-.5', '1.', '1e5', '-1e-5', '+inf.0', '-inf.0', '+nan.0', '+i', '-i', '1+i', '1@2', '+5i']
OTHERS = ['+', '-', '...', '..', '1+', '-1+', '+a', '-x', '1/', '/', '1.2.3', '1e', '+inf', '-.', '.a', '->x', '1x', '{a}', '@a', 'a#', 'a.b']
def symbol():
    k = R.random()
    if k < .1: s, bars = R.choice(NUMBERS + ['.', '', '#a', '#']), True
    elif k < .2: s, bars = R.choice(OTHERS), False
    elif k < .7: s, bars = R.choice('abcXYZ!$%&*/:<=>?^_~') + ''.join(R.choice('abcXYZ0123456789!$%&*/:<=>?^_~+-.@#') for _ in range(R.randrange(12))), False
    else: s = 'a' + characters(); bars = bool(re.search(r'[^!-~]|["\'(),;`|\[\]\\]', s))
    return f'|{hexadecimal(s)}|', quoted(s, '|') if bars else s, s
def number():
    n = R.choice([R.randrange(-1000, 1000), R.randrange(-2**60, 2**60), -2**60, 2**60 - 1, 10 ** R.randrange(18), 10 ** R.randrange(1, 18) - 1, R.randrange(-10**40, 10**40)])
    s = str(n)
    if R.random() < .1:
        d = R.randrange(2, 10 ** 20); g = math.gcd(n, d); s = str(n // g) + (f'/{d // g}' if d != g else '')
    return s, s, s
def flonum_datum():
    s = flonum_text(flonum()); return s, s, s
NAMES = {32: 'space', 10: 'newline', 9: 'tab', 13: 'return', 0: 'null', 7: 'alarm', 8: 'backspace', 127: 'delete', 27: 'escape'}
def character():
    n = R.choice([R.randrange(128), 0xe9, 0x3bb, 0x1f600])
    return f'#\\x{n:x}', '#\\' + (NAMES.get(n) or (f'x{n:x}' if n < 32 else chr(n))), chr(n)
def constant(): return (R.choice(['#t', '#f', '()']),) * 3
ATOMS = [string, symbol, symbol, number, number, flonum_datum, character, constant]
def datum(depth):
    k = R.random()
    if depth == 0 or k < .4: return R.choice(ATOMS)()
    if k < .5:
        prefix, name = R.choice([("'", 'quote'), ('`', 'quasiquote'), (',', 'unquote'), (',@', 'unquote-splicing')])
        a, w, d = datum(depth - 1)
        if prefix == ',' and a.startswith('|\\x40;'): prefix = '(unquote '; return f'(unquote {a})', f'(unquote {w})', f'(unquote {d})'
        return f'({name} {a})', prefix + w, prefix + d
    if k < .55:
        s = '#u8(' + ' '.join(str(R.randrange(256)) for _ in range(R.randrange(9))) + ')'; return s, s, s
    items = [datum(depth - 1) for _ in range(R.choice([1, 2, 3, 5, 12]))]
    if items[0][0] in ('|quote|', '|unquote|', '|quasiquote|'): items = items[:1]
    lists = [' '.join(i[j] for i in items) for j in range(3)]
    if k < .7: return tuple(f'#({l})' for l in lists)
    if k < .8:
        tail = R.choice([string, symbol, number])()
        return tuple(f'({l} . {t})' for l, t in zip(lists, tail))
    return tuple(f'({l})' for l in lists)

wrong = 0
def check(data):
    global wrong
    with tempfile.TemporaryDirectory() as directory:
        path = f'{directory}/data'
        with open(path, 'w', encoding='utf-8', newline='') as f: f.write('\n'.join(a for a, _, _ in data))
        run = subprocess.run([program, path], capture_output=True, timeout=600)
    lines = run.stdout.decode('utf-8', 'replace').split('\n')
    expected = [t.replace('\n', '~') for _, w, d in data for t in (w, d)]
    if run.returncode or lines[:-1] != expected:
        i = next((i for i, (a, b) in enumerate(zip(lines, expected)) if a != b), len(expected))
        wrong += sum(a != b for a, b in zip(lines, expected)) or 1
        print(f'WRONG, seed {seed}, status {run.returncode} {run.stderr.decode()[-500:]}\n    datum    {data[min(i, len(expected) - 1) // 2][0][:300]!r}\n'
              f'    got      {" ".join(lines[i:i+1])[:300]!r}\n    expected {" ".join(expected[i:i+1])[:300]!r}')
check([flonum_datum() for _ in range(count)])
for first in range(0, count, 200): check([datum(3) for _ in range(min(200, count - first))])
print(f'{2 * count} passed, 0 known deviations, {wrong} failed')   # see ../run.sh
sys.exit(wrong > 0)
