#!/usr/bin/env python3
"""The 128-bit powers of 10 for the Schubfach printer (lib/decimals.scm).

For every exponent e from -292 to 324, as one string of 617 * 16 bytes: each
entry is two words, the high 64 bits first, in the little-endian order of
every target with memory (x86-64, wasm).

    10^e * 2^i, rounded up, where i is such that the first bit is 1:
      p = 10^|e|, n = the number of bits of p
      e < 0:        ceil(2^(127+n) / p)
      n <= 128:     p * 2^(128-n)
      otherwise:    ceil(p / 2^(n-128))

Output: the bytes as a Scheme string literal with \\xHH; escapes, on one line (a newline would be a byte), and a report of the sizes.
"""
import sys

LOW, HIGH = -292, 324

def wide_power(e):
    p = 10 ** abs(e)
    n = p.bit_length()                      # %integer-length of a positive number
    if e < 0:
        x = -((-1 << (127 + n)) // p)       # quotient-up: ceil(2^(127+n) / p)
    elif n <= 128:
        x = p << (128 - n)
    else:
        x = -((-p) // (1 << (n - 128)))     # ceil(p / 2^(n-128))
    assert x.bit_length() == 128, (e, x.bit_length())
    assert x >= (1 << 127)                   # the first bit is 1
    return x

def main(out_path):
    entries = [wide_power(e) for e in range(LOW, HIGH + 1)]
    data = bytearray()
    for x in entries:
        data += (x >> 64).to_bytes(8, "little")                  # what load reads at +0: the high word
        data += (x & 0xFFFFFFFFFFFFFFFF).to_bytes(8, "little")   # what load reads at +8: the low word
    assert len(data) == 617 * 16
    text = "".join("\\x%02x;" % b for b in data)
    with open(out_path, "w") as f:     # one line: a newline inside a Scheme string is a byte
        f.write("(define %wide-powers \"" + text + "\")\n")
    print("entries: %d  bytes: %d  source: %d chars" % (len(entries), len(data), len(text)))
    # a few values to compare by hand
    for e in (-292, -1, 0, 1, 22, 23, 324):
        x = entries[e - LOW]
        print("e = %4d: high %016x low %016x" % (e, x >> 64, x & (1 << 64) - 1))

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "wide-powers.scm")
