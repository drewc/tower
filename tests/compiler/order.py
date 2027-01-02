#!/usr/bin/env python3
"""The C may not count on an order that C does not give: nowhere may one operand of an expression change sp or hp while another
one uses it. A call's arguments are operands, as are the two sides of = and of an operator. The macros of runtime/c/vm.h hide such
places, so this looks at the C after they are expanded, with libclang (the Python package `clang'). Not part of make check.

    tests/compiler/order.py                the runtime, the library and the compilers, as build/tower-compiler writes them
    tests/compiler/order.py file.c ...     these files
"""
import os, subprocess, sys, tempfile
from clang import cindex

K = cindex.CursorKind
NAMES = ('hp', 'sp')
root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))


def strip(c):
    while c.kind in (K.PAREN_EXPR, K.UNEXPOSED_EXPR, K.CSTYLE_CAST_EXPR):
        below = list(c.get_children())
        if not below:
            break
        c = below[-1]
    return c


def variable(c):
    c = strip(c)
    if c.kind == K.DECL_REF_EXPR and c.spelling in NAMES:
        return c.spelling
    if c.kind == K.MEMBER_REF_EXPR and c.spelling in NAMES:
        return 'vm.' + c.spelling


def first_or_last(c, words):
    tokens = [t.spelling for t in c.get_tokens()]
    return bool(tokens) and (tokens[0] in words or tokens[-1] in words)


def walk(c, found):
    """What c does with sp and hp: (changes it itself, uses it, uses it inside ({...}), gives its address to a function).
    A function runs before or after any other part of the expression, never at the same time: so two that change hp are
    in order, but a value of hp that is passed beside such a call may be the old one."""
    below = list(c.get_children())
    parts = [walk(x, found) for x in below]
    changed, used, inner, called = (set().union(*[p[i] for p in parts]) for i in range(4))
    kind = c.kind
    if kind in (K.DECL_REF_EXPR, K.MEMBER_REF_EXPR) and variable(c):
        used.add(variable(c))
    if kind == K.UNARY_OPERATOR and below and variable(below[0]):
        if first_or_last(c, ('++', '--')):
            changed.add(variable(below[0]))
        elif first_or_last(c, ('&',)):
            called.add(variable(below[0]))
            used.discard(variable(below[0]))
    if kind == K.StmtExpr:
        inner |= used
        used = set()
    unordered = kind in (K.CALL_EXPR, K.INIT_LIST_EXPR, K.ARRAY_SUBSCRIPT_EXPR, K.COMPOUND_ASSIGNMENT_OPERATOR)
    if kind == K.BINARY_OPERATOR:
        unordered = c.binary_operator.name not in ('Comma', 'LAnd', 'LOr')
    if unordered:
        for i, (w, u, _, f) in enumerate(parts):
            for j, (w2, u2, n2, f2) in enumerate(parts):
                wrong = (w & (w2 | u2 | n2 | f2)) | (f & u2)
                if i != j and wrong:
                    at = c.location
                    text = ' '.join(t.spelling for t in list(c.get_tokens())[:25])
                    found.setdefault((at.line, at.column), (sorted(wrong), text))
    if (kind == K.BINARY_OPERATOR and c.binary_operator.name == 'Assign') or kind == K.COMPOUND_ASSIGNMENT_OPERATOR:
        if variable(below[0]):
            changed.add(variable(below[0]))
    return changed, used, inner, called


def check(path):                        # -Dmusttail=: clang refuses some jumps that GCC takes, and only the syntax matters here
    resources = subprocess.check_output(['clang', '-print-resource-dir'], text=True).strip()
    unit = cindex.Index.create().parse(path, args=['-std=gnu2x', '-D_GNU_SOURCE', '-Dmusttail=', '-resource-dir', resources,
                                                   '-I', os.path.join(root, 'runtime', 'c')])
    errors = [str(d) for d in unit.diagnostics if d.severity >= 3]
    if errors:
        sys.exit('%s: %s' % (path, errors[0]))
    found = {}
    for f in unit.cursor.get_children():
        if f.kind == K.FUNCTION_DECL and f.is_definition():
            walk(f, found)
    print('%s: %d places' % (os.path.basename(path), len(found)))
    for (line, _), (names, text) in sorted(found.items())[:20]:
        print('  %d: %s: %s' % (line, ', '.join(names), text))
    return len(found)


def written_by_the_compiler(directory):
    compiler = os.path.join(root, 'build', 'tower-compiler')
    for name, options in (('library.c', ['--compile-library']), ('exact.c', ['--compile-exact-library']),
                          ('compiler.c', ['--small', 'src/main.scm']), ('r7rs.c', ['--small', 'src/r7rs-main.scm'])):
        path = os.path.join(directory, name)
        out = [path] if len(options) == 1 else ['-o', path]
        subprocess.run([compiler, '--library', 'lib/'] + options + out, cwd=root, check=True)
        yield path


with tempfile.TemporaryDirectory() as scratch:
    runtime = os.path.join(root, 'runtime', 'c')
    files = sys.argv[1:] or ([os.path.join(runtime, f) for f in sorted(os.listdir(runtime)) if f.endswith('.c')]
                             + list(written_by_the_compiler(scratch)))
    sys.exit(1 if sum([check(f) for f in files]) else 0)
