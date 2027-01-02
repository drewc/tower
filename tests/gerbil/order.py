#!/usr/bin/env python3
"""order.py directory < modules: the modules of Gerbil's library with the dependencies of each before it, one on a line.

What a module depends on are the names of other modules in its text. Gerbil's own build finds the order by itself, too."""
import os
import re
import sys

directory = sys.argv[1]
modules = [line.split()[1] for line in sys.stdin if line.startswith("module ")]
known, state, out = set(modules), {}, []


def names(module):
    todo, found = [os.path.join(directory, module + ".ss")], []
    while todo:
        path = todo.pop()
        if not os.path.exists(path):
            continue
        place = os.path.dirname(path)
        # comments go; so do strings, where a name is no import, but not before we have the paths of include
        text = re.sub(r'(#\\.|"(?:\\.|[^"\\])*")|;[^\n]*', lambda m: m.group(1) or "", open(path, errors="replace").read())
        for x in re.findall(r"(?<![^\s()\[\]'])(:std/[^\s()\[\]]+|\.\.?/[^\s()\[\]\"]+)", re.sub(r'#\\.|"(?:\\.|[^"\\])*"', '""', text)):
            found.append(x[5:] if x[0] == ":" else os.path.normpath(os.path.join(os.path.relpath(place, directory), x)))
        todo += [os.path.join(place, x) for x in re.findall(r'\(include "([^"~]+)"\)', text)]
    return [x for x in found if x in known and x != module]


def visit(module):
    if module in state:
        if state[module] == "open":
            sys.exit("the modules depend on each other: " + module)
        return
    state[module] = "open"
    for x in names(module):
        visit(x)
    state[module] = "done"
    out.append(module)


sys.setrecursionlimit(10000)
for m in modules:
    visit(m)
print("\n".join(out))
