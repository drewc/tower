#!/usr/bin/env python3
"""Random programs of several modules, changed step by step and built again each time.

    projects.py [--tree DIR] [--first N] [--count N] [--only N,N] [--steps N] [--jobs N] [--quick]
                [--build DIR] [--opt=-O2] [--no-reduce]
    projects.py --show N        print project N at each step

--tree is the system to test: DIR/bin/tower and DIR/build/seed. The same number always gives
the same project. After each change, `tower -s` builds in the same directory, where it finds
what it compiled before; it is called from different directories. Then:

    output, status and error must be those of the same program in one file, run by the
    seed, which knows nothing of modules (see `flat`);
    now and then those of `tower run`, which uses the same compiled modules, too;
    at the end, all that is in .tower must be, byte for byte, what a build from nothing
    makes in another directory; and the program compiled at once must give the same output.

A project has 2 to 4 modules and a main program. Modules export procedures that are inlined
or not, or specialized for a procedure; constants; variables that they assign, or others; records;
host functions whose value is in a header or an option of the C compiler;
macros, with helpers of their own; and some have so many procedures that their C has several parts. Names are few, so that modules, the main program and the
library often have different things of one name. See `Project` for what a step changes.

A project that goes wrong is reduced: steps, modules and definitions are removed for as long as it
goes wrong in the same way. It is left in the directory failure-N, with a script to repeat it.
"""
import argparse, copy, os, random, re, shutil, sys, threading, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE + '/../compiler/fuzz')
from limited import run, stop_all_on_signals
os.environ['TOWER_LANGUAGE'] = 'core'      # of files without imports

ROOT = os.path.dirname(os.path.dirname(HERE))
LIBRARY = {'abs': 1, 'min': 2, 'max': 2, 'gcd': 2, 'modulo': 2}      # name -> number of arguments; modules may have their own
NAMES = ['area', 'size', 'step', 'mix', 'unit', 'level', 'total', 'twice']
FILES = ['util', 'shapes', 'data', 'core']

# ---- Forms: strings, lists, and tuples for what depends on where the text is:
#
#   ('ref', id, pattern)    a name that definition id makes: 'set-{}!', usually just '{}'
#   ('own', id)             the full name, in the expansion of a macro
#   ('new', id, {field: form})      a record; fields may have been added since
#   ('host', id)            a definition in C: its value is in a header, or an option of the C compiler


def settled(path):
    """What is in a compiled file, but for the hashes of texts: they are not brought up to date after a
    change of comments. The hash after each of them, of what the reader makes of the text, must be right."""
    with open(path, 'rb') as f:
        data = f.read()
    return data if path.endswith(('.o', '.c', '.so')) else re.sub(rb'(\("[^"]*" )-?\d+ (-?\d+\))', rb'\1\2', data)


def walk(form, visit):
    visit(form)
    if isinstance(form, list):
        for f in form:
            walk(f, visit)
    elif isinstance(form, tuple) and form[0] == 'new':
        for f in form[2].values():
            walk(f, visit)


def references(form):
    """[(id, pattern)]"""
    found = []
    def visit(f):
        if isinstance(f, tuple):
            found.append((f[1], 'make-{}' if f[0] == 'new' else f[2] if f[0] == 'ref' else '{}'))
    walk(form, visit)
    return found


class Clash(Exception):
    """This project cannot be written down: names are in each other's way."""


class Text:
    """The files of a state of a project; or with flat, a single one."""
    def __init__(self, state, flat=False):
        self.state, self.flat, self.defs = state, flat, state['defs']
        self.modules = state['modules']
        self.order = []                         # modules that run, in this order
        self.reach(len(self.modules) - 1)

    def reach(self, i):
        for j in self.modules[i]['uses']:
            if j not in self.order:
                self.reach(j)
        self.order.append(i)

    def names(self, id):
        d = self.defs[id]
        return [p.format(d['name']) for p in patterns(d)]

    def imports(self, i):
        """The lines (use ...), and {short name: id} for what they import."""
        needed, lines, seen = {}, [], {}
        for d in self.own(i):
            for id, p in references(d['forms']):
                needed.setdefault(self.defs[id]['module'], set()).add((p.format(self.defs[id]['name']), id))
        for j, whole in self.modules[i]['uses'].items():
            exported = {n: d['id'] for d in self.own(j) if d['export'] for n in self.names(d['id'])}
            path = os.path.relpath(self.path(j), os.path.dirname(self.path(i)) or '.')
            if whole and not set(exported) & set(seen) or not exported:
                seen.update(exported)
                lines.append(f'(use "{path}")')
            else:
                free = [n for n in exported if n not in seen]
                wanted = [n for n in free if (n, exported[n]) in needed.get(j, ())] or free[:1]
                if not wanted:
                    raise Clash
                seen.update({n: exported[n] for n in wanted})
                lines.append(f'(use "{path}" {" ".join(wanted)})')
        for d in self.own(i):                   # the macro would win, against `define', too
            if d['spec'][0] != 'macro' and any(n in seen and self.defs[seen[n]]['spec'][0] == 'macro' for n in self.names(d['id'])):
                raise Clash
        return lines, seen

    def own(self, i):
        return [d for d in self.defs.values() if d['module'] == i]

    def path(self, i):
        m = self.modules[i]
        return (m['directory'] + '/' if m['directory'] else '') + m['file'] + '.scm'

    def show(self, form, i, seen):
        """In module i, which sees these names of others."""
        s = lambda f: self.show(f, i, seen)
        mine = {n: d['id'] for d in self.own(i) for n in self.names(d['id'])}
        if isinstance(form, str):
            if self.flat and form in LIBRARY:
                id = mine.get(form, seen.get(form))
                return form if id is None else self.flat_name(id, '{}')
            return form
        if isinstance(form, list):
            return '(' + ' '.join(map(s, form)) + ')'
        kind, id = form[:2]
        if kind == 'host':
            d = self.defs[id]
            option = d['spec'][0] == 'option'
            if self.flat:
                return f"(define ({self.flat_name(id, '{}')}) {self.state['option'] if option else d['value']})"
            return f"(define-host ({d['name']}) int (c \"{'OPTION' if option else f'VALUE{id}'} + 0\"))"
        if kind == 'own':
            return "'" + self.flat_name(id, '{}') if self.flat else f'(own-name {self.defs[id]["name"]})'
        pattern = 'make-{}' if kind == 'new' else form[2]
        name = pattern.format(self.defs[id]['name'])
        if self.flat:
            name = self.flat_name(id, pattern)
        elif self.defs[id]['module'] != i and mine.get(name, seen.get(name)) != id:
            name = f"{self.modules[self.defs[id]['module']]['name']}#{name}"
        if kind == 'ref':
            return name
        return '(' + ' '.join([name] + [s(form[2].get(f, '0')) for f in self.defs[id]['fields']]) + ')'

    def flat_name(self, id, pattern):
        return pattern.format(f"{self.defs[id]['name']}~{self.defs[id]['module']}")

    def body(self, i, seen, part):
        fill, m = [], self.modules[i]
        if not part:                            # so much that the C of the module has several parts
            fill = [f"(define (fill-{m['name']}-{k} x l) (if (= x 0) (list 'fill{n} {n} \"fill {n}\" (length l)) (fill-{m['name']}-{k} (- x 1) (cons (list x {n} (* x {n})) l))))"
                    for k, n in m['fill']]
        lines = fill[::2]
        for d in self.own(i):
            if d['part'] == part:
                forms = d['forms']
                if d['spec'][0] == 'record':
                    forms = [['define-record', ('ref', d['id'], '{}'), *d['fields']]] + forms
                if d['later']:
                    forms = forms + [['set!', ('ref', d['id'], '{}'), ['+', ('ref', d['id'], '{}'), str(d['later'])]]]
                lines += [self.show(f, i, seen) for f in forms]
        calls = ' '.join(f"(fill-{m['name']}-{k} 2 '())" for k, n in m['fill'])
        return lines + fill[1::2] + ([f'(display (list {calls})) (newline)'] if fill else [])

    def files(self):
        """{path: text}"""
        result = {}
        for i in self.order:
            m, last = self.modules[i], i == len(self.modules) - 1
            uses, seen = self.imports(i)
            top = ['(exact-numbers)'] if m['exact'] else []
            if m['name'] != m['file'] and not last:
                top.append(f"(module-name {m['name']})")
            top += [f'; comment {k}' for k in range(m['comments'])]
            if m['broken']:
                uses = uses + [m['broken']]
            if not last:
                exported = [n for d in self.own(i) if d['export'] for n in self.names(d['id'])]
                uses.append('(export' + ''.join(' ' + n for n in exported) + ')')
            if any(d['spec'][0] == 'header' for d in self.own(i)):
                uses.append(f'(host-declare (c "#include \\"{m["name"]}.h\\""))')
            part = self.body(i, seen, True)
            if part:
                result[self.path(i)[:-4] + '-part.scm'] = '\n'.join(part) + '\n'
                uses.append(f"(include \"{m['file']}-part.scm\")")
            end = [f"(display \"{m['name']} {m['effect']}\") (newline)"] if m['effect'] else []
            result[self.path(i)] = '\n'.join(top + uses + self.body(i, seen, False) + end
                                             + (self.checks(i, seen) if last else []) + [f'; end {k}' for k in range(m['after'])]) + '\n'
        return result

    def headers(self, more=0):
        """{file: text}. They are in a directory of their own."""
        return {f"{m['name']}.h": ''.join(f"#define VALUE{d['id']} {d['value'] + more}\n" for d in self.own(i) if d['spec'][0] == 'header')
                for i, m in enumerate(self.modules)}

    def one_file(self, tree):
        lines = [f'(include "{tree}/lib/all.scm")']
        for i in self.order:
            m, seen = self.modules[i], self.imports(i)[1]
            lines += self.body(i, seen, True) + self.body(i, seen, False)
            if m['effect']:
                lines.append(f"(display \"{m['name']} {m['effect']}\") (newline)")
        return '\n'.join(lines + self.checks(len(self.modules) - 1, seen)) + '\n'

    def checks(self, i, seen):
        """What the main program prints."""
        return ['(define (report c) (if (condition? c) (list (condition-kind c) (condition-message c) (condition-irritants c)) (list \'raised c)))',
                '(define (check what thunk) (display what) (display ": ") (display (try thunk report)) (newline))'] + \
            [f"(check {k} (lambda () {self.show(form, i, seen)}))" for k, form in self.state['checks'].items()] + \
            [self.show(self.state['end'], i, seen)]


def patterns(d):
    """What a definition defines."""
    if d['spec'][0] == 'record':
        return ['make-{}', '{}?'] + ['{}-' + f for f in d['fields']]
    return ['{}', 'set-{}!'] if d['spec'][0] == 'variable' else ['{}']


# ---- Projects ---------------------------------------------------------------------------

class Project:
    """states: [(state, action)]. An action is something to do before the build."""
    def __init__(self, number, steps, without=(), kinds=()):
        self.without, self.kinds = without, kinds
        steps = len(kinds) or steps
        self.rng, self.rng2 = random.Random(number), random.Random(f'fill {number}')
        while True:
            try:
                self.id = 0
                self.state = self.first()
                Text(self.state).files()
                self.states = [(self.state, None)]
                while len(self.states) <= steps:
                    self.states.append(self.step())
                return
            except Clash:
                continue

    def chance(self, p):
        return self.rng.random() < p

    def pick(self, l):
        return self.rng.choice(list(l))

    def number(self):
        return str(self.rng.randint(1, 60))

    def first(self):
        n = self.pick([2, 3, 3, 4])
        names = self.rng.sample(FILES, n)
        modules = []
        for i in range(n + 1):
            main = i == n
            uses = {j: self.chance(.6) for j in range(i) if self.chance(.75 if main else .6)}
            if main and not uses:
                uses = {n - 1: True}
            modules.append({'name': 'main' if main else names[i], 'file': 'main' if main else self.pick([names[i], names[i], 'util']),
                            'directory': '' if main else self.pick(['', '', 'a', 'b']), 'uses': dict(self.rng.sample(sorted(uses.items()), len(uses))),
                            'exact': self.chance(.1), 'comments': 0, 'after': 0, 'broken': None, 'effect': self.pick([0, 0, 1])})
        paths = set()
        for m in modules:                       # two files of one name need two directories
            while (m['directory'], m['file']) in paths:
                m['file'] = m['name']
                if (m['directory'], m['file']) in paths:
                    m['directory'] = 'c'
            paths.add((m['directory'], m['file']))
        for m in modules:
            m['fill'] = [[k, self.rng2.randint(1, 60)] for k in range(self.rng2.choice([0, 0, 0, 12, 24]))]
        self.state = {'modules': modules, 'defs': {}, 'checks': {}, 'end': ['newline'], 'option': 1}
        for i in range(n + 1):
            for _ in range(self.pick([1, 2]) if i == n else self.pick([2, 3, 4, 5])):
                self.add(i)
        for kind in 'header', 'option':         # or else a change of them would often show nothing
            self.add(self.pick(modules[n]['uses']), kind=kind)
        self.add_checks()
        self.state['end'] = self.pick([['newline'], ['newline'], ['exit', '3'], ['car', '5'], ['error', '"at the end"', '7'], self.expression(n, [], 2)])
        return self.state

    def add(self, i, name=None, kind=None):
        """A definition for module i."""
        taken = {n for d in self.state['defs'].values() if d['module'] == i for n in Text(self.state).names(d['id'])}
        if name is None:
            free = [n for n in NAMES * 4 + list(LIBRARY) * (not kind) if n not in taken]
            if not free:
                return
            name = self.pick(free)
        self.id += 1
        main = i == len(self.state['modules']) - 1
        spec = ('procedure', LIBRARY[name]) if name in LIBRARY else (kind,) if kind else self.pick(
            [('procedure', 1)] * 3 + [('procedure', 2), ('higher', 2), ('constant',), ('constant',), ('value',), ('list',), ('variable',), ('record',), ('record',), ('header',)] + [('macro', 1)] * 3)
        d = {'id': self.id, 'module': i, 'name': name, 'spec': spec, 'export': self.chance(.85), 'part': not main and self.chance(.15), 'later': 0,
             'fields': ['x', 'y'], 'forms': [], 'value': self.rng.randint(1, 60)}
        d['forms'] = self.forms(d)
        self.state['defs'][self.id] = d
        return d

    def forms(self, d):
        """New ones, that can be used like the old ones."""
        i, me, kind = d['module'], ('ref', d['id'], '{}'), d['spec'][0]
        e = lambda variables, depth: self.expression(i, variables, depth, before=d['id'])
        if d['name'] in LIBRARY:                # calls nothing, as others may call it without knowing: no circles
            params = ['x', 'y'][:LIBRARY[d['name']]]
            body = self.pick([['+', 'x', self.number()], ['if', ['<', 'x', self.number()], self.number(), 'x'], ['-', params[-1], self.number()], self.number()])
            return [['define', [me, *params], self.pick([body, ['if', ['>', 'x', '500'], [me, ['-', 'x', '400'], *params[1:]], body]])]]
        if kind == 'procedure':
            params = ['x', 'y'][:d['spec'][1]]
            if self.chance(.6):                 # may be inlined
                return [['define', [me, *params], e(params, self.pick([1, 1, 2]))]]
            return [['define', [me, *params], ['if', ['>', 'x', '500'], [me, ['-', 'x', '400'], *params[1:]], e(params, 3)]]]
        if kind == 'higher':
            return [['define', [me, 'p', 'n'], self.pick([
                ['let', 'loop', [['i', '0'], ['s', self.number()]], ['if', ['<', 'i', '3'], ['loop', ['+', 'i', '1'], ['remainder', ['+', 's', ['p', ['+', 'n', 'i']]], '1009']], 's']],
                ['p', ['+', ['p', 'n'], self.number()]], ['if', ['>', 'n', '500'], [me, 'p', ['-', 'n', '400']], ['+', ['p', 'n'], self.number()]]])]]
        if kind == 'constant':
            return [['define', me, self.number()]]
        if kind == 'value':
            return [['define', me, e([], 2)]]
        if kind == 'list':
            return [['define', me, self.pick([["quote", [self.number(), self.number()]], ['list', self.number(), e([], 1)]])]]
        if kind == 'variable':
            return [['define', me, self.number()], ['define', [('ref', d['id'], 'set-{}!'), 'x'], ['set!', me, ['+', 'x', self.number()]], me]]
        if kind == 'record':
            return []
        if kind in ('header', 'option'):
            return [('host', d['id'])]
        # A macro may use its module: when it runs, or in what it returns.
        helpers = [h for h in self.state['defs'].values() if h['module'] == i and h['spec'] == ('procedure', 1) and h['id'] < d['id']]
        usable = [h for h in helpers if not self.uses_others(h)]
        inner = ['list', "'+", 'x', self.number()]
        if helpers and self.chance(.6):
            inner = ['list', ('own', self.pick(helpers)['id']), inner]
        elif usable and self.chance(.5):
            inner = ['list', "'+", 'x', [('ref', self.pick(usable)['id'], '{}'), self.number()]]
        return [['define-macro', [me, 'x'], ['list', "'remainder", inner, '1009']]]

    def uses_others(self, d):
        """Whether it needs another module, or something with a value: a macro cannot call that while it runs."""
        for id, _ in references(d['forms']):
            other = self.state['defs'][id]
            if id != d['id'] and (other['module'] != d['module'] or other['spec'][0] != 'procedure' or self.uses_others(other)):
                return True
        text = []
        walk(d['forms'], lambda f: text.append(f) if isinstance(f, str) else None)
        return bool(set(text) & set(LIBRARY))   # which may be those of another module

    def expression(self, i, variables, depth, before=10 ** 9):
        """Its value is a small integer."""
        e = lambda v=variables: self.expression(i, v, depth - 1, before)
        visible = [d for d in self.state['defs'].values() if d['id'] < before and (d['module'] == i or d['module'] in self.state['modules'][i]['uses'])]
        if depth <= 0 or self.chance(.1):
            return self.pick(variables) if variables and self.chance(.6) else self.number()
        if visible and self.chance(.65):
            return self.call(self.pick(visible), e)
        f = self.pick(LIBRARY)
        return self.pick([['+', e(), e()], ['-', e(), e()], ['remainder', ['*', e(), self.number()], '1009'], ['if', ['<', e(), e()], e(), e()],
                          ['let', [['v', e()]], e([*variables, 'v'])], [f, *[['+', ['abs', e()], '1'] if f == 'modulo' and k else e() for k in range(LIBRARY[f])]]])

    def call(self, d, e):
        me, kind = ('ref', d['id'], '{}'), d['spec'][0]
        if kind in ('procedure', 'macro'):
            return ['remainder', [me, *[e() for _ in range(d['spec'][1])]], '1009']
        if kind == 'higher':
            others = [o for o in self.state['defs'].values() if o['spec'] == ('procedure', 1) and o['id'] < d['id'] and o['module'] == d['module']]
            p = ('ref', self.pick(others)['id'], '{}') if others and self.chance(.4) else ['lambda', ['z'], ['remainder', ['+', 'z', self.number()], '1009']]
            return [me, p, e()]
        if kind in ('header', 'option'):
            return [me]
        if kind == 'list':
            return ['apply', '+', me]
        if kind == 'variable':
            return self.pick([me, me, [('ref', d['id'], 'set-{}!'), e()], ['begin', ['set!', me, e()], me]])
        if kind == 'record':
            f = self.pick(['x', 'y'])
            return [('ref', d['id'], '{}-' + f), ('new', d['id'], {'x': e(), 'y': e()})]
        return me

    def add_checks(self):
        """Use everything that the main program can see, or else a wrong step would not show."""
        main = len(self.state['modules']) - 1
        self.state['checks'] = {}
        for d in list(self.state['defs'].values()):
            if d['module'] == main or d['module'] in self.state['modules'][main]['uses']:
                self.state['checks'][len(self.state['checks'])] = self.call(d, lambda: self.expression(main, [], 1))
                if d['spec'][0] == 'record':
                    self.state['checks'][len(self.state['checks'])] = [('ref', d['id'], '{}-x'), self.number()]     # an error
        for f, n in LIBRARY.items():            # whose is it?
            self.state['checks'][len(self.state['checks'])] = [f, *['7', '3'][:n]]

    # ---- Steps

    def step(self):
        for _ in range(50):
            before = self.state
            self.state = copy.deepcopy(before)
            for m in self.state['modules']:
                m['broken'] = None
            repaired = any(m['broken'] for m in before['modules'])
            action = self.change() if not repaired or self.chance(.5) else ('repair',)
            if action:
                if action[0] not in ('touch', 'old', 'nothing'):
                    self.change_fill(self.rng2.choice(self.state['modules'])['fill'])
                try:
                    Text(self.state).files()
                    return self.state, action
                except Clash:
                    pass
            self.state = before
        raise Clash

    def change_fill(self, fill):
        """One procedure more or less, or another number in one."""
        kind = self.rng2.choice(['more', 'less', 'number', 'number', 'swap'])
        if len(fill) > 1:
            k = self.rng2.randrange(len(fill) - 1)
            if kind == 'more':
                fill.insert(k, [max(j for j, _ in fill) + 1, self.rng2.randint(1, 60)])
            elif kind == 'less':
                del fill[k]
            elif kind == 'number':
                fill[k][1] += 1
            else:
                fill[k], fill[k + 1] = fill[k + 1], fill[k]

    def change(self):
        """Change the state, and say what was done; or None if that does not work here."""
        s = self.state
        running = [i for i in Text(s).order if i != len(s['modules']) - 1]
        i = self.pick(running)
        defs = [d for d in s['defs'].values() if d['module'] == i]
        m = s['modules'][i]
        elsewhere = {id for o in s['defs'].values() for id, _ in references(o['forms']) if s['defs'][id]['module'] != o['module']}
        kinds = {}                              # mostly something that other modules use, of any kind
        for o in defs:
            if o['id'] in elsewhere:
                kinds.setdefault(o['spec'][0], []).append(o)
        d = self.pick(kinds[self.pick(sorted(kinds))]) if kinds and self.chance(.6) else self.pick(defs)
        used = {id for o in s['defs'].values() for id, _ in references(o['forms'])} | {id for f in [*s['checks'].values(), s['end']] for id, _ in references(f)}
        kind = self.pick(['number'] * 5 + ['body'] * 4 + ['field'] * 3 + ['later'] * 3 + ['comment'] * 2 + ['export'] * 2 + ['add'] * 3 + ['remove'] * 2
                         + ['rename'] * 2 + ['move', 'part', 'part', 'effect', 'order', 'back', 'back', 'back'] + ['touch'] * 2 + ['old', 'nothing', 'lose', 'damage', 'load', 'load', 'break']
                         + [k for k in ('header', 'header', 'options', 'options', 'two', 'two', 'interrupt', 'interrupt', 'relative') if k not in self.without])
        if self.kinds:
            kind = self.kinds[len(self.states) - 1]
            if kind in ('number-used', 'number-included'):      # of what another module uses; of what is in an included file
                chosen = [o for o in s['defs'].values() if o['module'] in running and (o['part'] if kind == 'number-included' else o['id'] in {
                    id for u in s['defs'].values() if u['module'] in running for id, _ in references(u['forms']) if s['defs'][id]['module'] != u['module']})]
                if not chosen:
                    return None
                d, kind = self.pick(chosen), 'number'
        rare = {'field': ['record'], 'later': ['constant', 'value'], 'header': ['header']}.get(kind)
        if rare:
            d = self.pick([o for o in s['defs'].values() if o['spec'][0] in rare and o['module'] in running] or [d])
        what = f"{s['modules'][d['module']]['name']} {d['name']}"
        if kind == 'number':                    # in the text of a definition
            places = []
            walk(d['forms'], lambda f: places.append(f) if isinstance(f, list) and any(isinstance(x, str) and x.isdigit() and x not in ('0', '1', '3', '400', '500', '1009') for x in f) else None)
            if not places:
                return None
            f = self.pick(places)
            k = self.pick([k for k, x in enumerate(f) if isinstance(x, str) and x.isdigit()])
            if f[k] in ('0', '1', '3', '400', '500', '1009'):
                return None
            f[k] = str(int(f[k]) + self.pick([1, 5]))
        elif kind == 'body':
            helps_macro = any(('own', d['id']) and o['spec'][0] == 'macro' and any(id == d['id'] for id, _ in references(o['forms'])) for o in defs)
            if d['spec'][0] in ('record', 'header', 'option') or helps_macro:
                return None
            d['forms'] = self.forms(d)
        elif kind == 'field':
            if d['spec'][0] != 'record':
                return None
            if len(d['fields']) < 4 and self.chance(.6):
                d['fields'].insert(self.rng.randint(0, len(d['fields'])), f"f{len(d['fields'])}")
            else:
                self.rng.shuffle(d['fields'])
        elif kind == 'later':                   # a constant is assigned, or no longer
            if d['spec'][0] not in ('constant', 'value'):
                return None
            d['later'] = 0 if d['later'] else self.rng.randint(1, 50)
        elif kind == 'header':
            if d['spec'][0] != 'header':
                return None
            d['value'] += 1
        elif kind == 'options':
            s['option'] += self.pick([1, 1, -1])
        elif kind == 'comment':
            m[self.pick(['comments', 'after'])] += 1
        elif kind == 'export':
            d['export'] = not d['export']
        elif kind == 'add':                     # perhaps with a name of the library
            free = [n for n in [*LIBRARY, *NAMES[:3]] if n not in [n for o in defs for n in Text(s).names(o['id'])]]
            if not free:
                return None
            d = self.add(i, self.pick(free))
            d['export'] = True
            what = f"{m['name']} {d['name']}"
        elif kind == 'remove':
            if d['id'] in used or len(defs) == 1:
                return None
            del s['defs'][d['id']]
        elif kind == 'rename':
            free = [n for n in NAMES if n not in [n for o in defs for n in Text(s).names(o['id'])]]
            if d['name'] in LIBRARY or not free:
                return None
            d['name'] = self.pick(free)
        elif kind == 'move':
            m['directory'], m['file'] = self.pick(['', 'a', 'd']), self.pick([m['name'], 'moved'])
            if len({(o['directory'], o['file']) for o in s['modules']}) < len(s['modules']):
                return None
        elif kind == 'part':
            d['part'] = not d['part']
        elif kind == 'effect':
            m['effect'] += 1
        elif kind == 'order':                   # of the uses, and so in which modules run
            user = s['modules'][self.pick(range(len(s['modules'])))]
            if len(user['uses']) < 2:
                return None
            user['uses'] = {j: self.chance(.6) for j in self.rng.sample(list(user['uses']), len(user['uses']))}
            what = user['name']
        elif kind == 'back':                    # to an earlier state
            if len(self.states) < 2:
                return None
            k = self.rng.randrange(len(self.states) - 1)
            self.state = copy.deepcopy(self.states[k][0])
            if any(m['broken'] for m in self.state['modules']):
                return None
            what = f'step {k}'
        elif kind == 'break':
            circle = [k for k in running if i in s['modules'][k]['uses']]
            text = Text(s)
            m['broken'] = self.pick(['(define (unfinished', '(use "nowhere.scm")', '(let ((x)) x)'] + [
                f'(use "{os.path.relpath(text.path(k), os.path.dirname(text.path(i)) or ".")}")' for k in circle])
            what = f"{m['name']}: {m['broken']}"
        return kind, what, self.rng.random()


# ---- Building and comparing ----------------------------------------------------------------------

class Wrong(Exception):
    """what: the kind of difference; the rest is for people."""
    def __init__(self, what, details=''):
        super().__init__(what)
        self.what, self.details = what, details


def write_files(directory, files):
    """Leaves alone what has not changed: as an editor would."""
    os.makedirs(directory, exist_ok=True)
    for where, below, names in os.walk(directory):
        if '.tower' in below:
            below.remove('.tower')
        for n in names:
            p = os.path.relpath(os.path.join(where, n), directory)
            if p.endswith(('.scm', '.h')) and p not in files:
                os.remove(os.path.join(directory, p))
    for p, text in files.items():
        path = os.path.join(directory, p)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if not os.path.exists(path) or open(path).read() != text:
            with open(path, 'w') as f:
                f.write(text)


def compiled_files(directory):
    return sorted(os.path.relpath(os.path.join(w, n), directory) for w, _, names in os.walk(directory) if '.tower' in w.split('/') for n in names)


class Tester:
    def __init__(self, options):
        self.options, self.tree = options, os.path.abspath(options.tree)
        self.counts, self.lock = {}, threading.Lock()

    def tower(self, directory, *arguments, seconds=600, **env):
        cwd = {'PWD': directory}
        return run(['sh', '-c', 'cd "$1" && shift && exec "$@"', 'sh', directory, self.tree + '/bin/tower', *arguments], seconds, 1500,
                   env={**os.environ, **cwd, 'OPT': self.options.opt, 'JOBS': '1', 'TOWER_MEMORY': '1500', 'TOWER_CACHE': '', 'TOWER_STORE': '', **env})

    def place(self, work, luck):
        """Where to call tower from, and how the project's directory is called there."""
        places = [(work, ''), (work, ''), (os.path.dirname(work), 'work/'), ('/', work[1:] + '/'), (os.path.dirname(work), work + '/')]
        below = sorted(n for n in os.listdir(work) if n != '.tower' and os.path.isdir(f'{work}/{n}'))
        if below:
            places.append((f'{work}/{below[0]}', '../'))
        return places[int(luck * 997) % len(places)]

    def outcome(self, result, own_names=False):
        """What must be the same everywhere: output, status, and the message of an error (not the backtrace,
        as inlined procedures have no frames)."""
        status, out, err = result
        err = [l for l in err.decode('utf-8', 'replace').split('\n') if l.startswith(('error', 'fatal'))][:1]
        text = f"{out.decode('utf-8', 'replace')}\nstatus {status}\n{''.join(err)}"
        # The compiler says more about the procedure than the seed
        text = re.sub(r'(wrong number of arguments: #<procedure)[^>]*>( takes .*?,)? got', r'\1> got', text)
        # In one file, a name is called name~module. In a module, others may say module#name.
        return re.sub(r'~\d+', '', re.sub(r'\b[a-z]+#', '', text)) if own_names else text

    def program(self, directory, name='program'):
        return run([f'{directory}/{name}'], 20, 900, env={**os.environ, 'TOWER_MEMORY': '900'})

    def count(self, what):
        with self.lock:
            self.counts[what] = self.counts.get(what, 0) + 1

    def check(self, states, directory, thorough=True):
        """Build all the states, one after the other, in one directory. Raises Wrong."""
        shutil.rmtree(directory, ignore_errors=True)
        work = directory + '/work'
        for k, (state, action) in enumerate(states):
            kind, luck = action[0] if action else 'first', action[2] if action and len(action) > 2 else 0
            try:
                text = Text(state)
                files = text.files()
            except Clash:
                raise Wrong('cannot be written')
            write_files(work, files)
            headers = directory + '/headers'
            write_files(headers, text.headers())
            options = [f"-DOPTION={state['option']}", '-I' + headers]
            self.act(kind, luck, work, files, text, options)
            before = {p: os.stat(f'{work}/{p}').st_mtime_ns for p in compiled_files(work)}
            self.spoil(work + '/program', luck)
            here, to = self.place(work, luck)
            relative = [options[0], '-I' + os.path.relpath(headers, here)] if kind == 'relative' else options
            built = self.tower(here, '-s', to + 'main.scm', '-o', to + 'program', *relative)
            self.count('builds')
            where = f'step {k}, {" ".join(map(str, (action or ["first"])[:2]))}'
            if any(m['broken'] and i in text.order for i, m in enumerate(state['modules'])):
                whole = self.tower(here, '-c', to + 'main.scm', '-o', to + 'whole.c', *options)
                messages = [[l for l in r[2].decode('utf-8', 'replace').split('\n') if 'error' in l][:1] for r in (built, whole)]
                if built[0] == 0 or whole[0] == 0:
                    raise Wrong('a mistake is accepted', f'{where}: status {built[0]}, at once {whole[0]}')
                if messages[0] != messages[1] and not all('modules use each other' in str(m) for m in messages):     # told from where it is found
                    raise Wrong('another message', f'{where}:\n{messages[0]}\nat once:\n{messages[1]}')
                continue
            if built[0] != 0:
                raise Wrong('does not build', f'{where}: status {built[0]}\n' + built[2].decode('utf-8', 'replace')[-1500:])
            if kind in ('touch', 'old', 'nothing') and k > 0 and (states[k - 1][1] or ['first'])[0] not in ('relative', 'break') and any(os.stat(f'{work}/{p}').st_mtime_ns != t for p, t in before.items()
                    if p.endswith('.o') and '.main.' not in p):     # which has the path of the main program as it was given
                raise Wrong('compiled again for nothing', where)
            with open(directory + '/flat.scm', 'w') as f:
                f.write(Text(state, True).one_file(self.tree))
            expected = self.outcome(run([self.tree + '/build/seed', directory + '/flat.scm'], 60, 300), True)
            separate = self.outcome(self.program(work))
            if self.outcome(self.program(work), True) != expected:
                raise Wrong('another result', f'{where}\n--- expected, by the seed:\n{expected}\n--- tower -s:\n{separate}')
            if kind == 'load' or luck > .75 or (thorough and k == len(states) - 1):
                written = ''.join(' ' + o for o in options)     # as bin/tower does; or else they are others, and all is compiled again
                loaded = self.outcome(self.tower(here, 'run', to + 'main.scm', seconds=60, CFLAGS=written))
                self.count('tower run')
                if loaded != separate:
                    raise Wrong('another result of tower run', f'{where}\n--- tower -s:\n{separate}\n--- tower run:\n{loaded}')
        if thorough and not any(m['broken'] for m in states[-1][0]['modules']):
            lost = any((a or ['first'])[0] in ('two', 'interrupt', 'lose') for _, a in states)
            self.compare_with_new(directory, work, files, separate, options, where, lost)

    def compare_with_new(self, directory, work, files, separate, options, where, lost):
        """lost: may a part of a module be missing? We have removed one (lose), or another compiler, with other
        options, has put its own parts in the place of ours; if it was killed before it replaced the module, that
        one is still right."""
        new = directory + '/new'
        write_files(new, files)
        again = self.tower(work, '-s', 'main.scm', '-o', 'program', *options)      # after `tower run', and `relative'
        built = self.tower(new, '-s', 'main.scm', '-o', 'program', *options)
        self.count('builds from nothing')
        if built[0] != 0 or again[0] != 0:
            raise Wrong('does not build from nothing', f'{where}: {built[0]} {again[0]}\n' + (built[2] + again[2]).decode('utf-8', 'replace')[-1500:])
        for p in compiled_files(new):
            if p.endswith('.linked'):           # it has the path of the executable
                continue
            if not os.path.exists(f'{work}/{p}'):
                if not (lost and '.parts/' in p):
                    raise Wrong('missing: ' + os.path.splitext(p)[1], f'{where}: {p}')
                self.count('missing parts')
            elif settled(f'{work}/{p}') != settled(f'{new}/{p}'):
                raise Wrong('not as from nothing: ' + os.path.splitext(p)[1], f'{where}: {p}')
        if self.outcome(self.program(new)) != separate:
            raise Wrong('another result from nothing', where)
        if self.options.whole:
            whole = self.tower(new, '--whole', 'main.scm', '-o', 'whole', *options, OPT='-O0')
            self.count('whole programs')
            got = self.outcome(self.program(new, 'whole')) if whole[0] == 0 else f'status {whole[0]}\n' + whole[2].decode('utf-8', 'replace')[-1500:]
            if got != separate:
                raise Wrong('another result at once', f'{where}\n--- tower -s:\n{separate}\n--- at once:\n{got}')

    def slowly(self, directory):
        """The environment for a compiler that takes its time when it renames files."""
        os.makedirs(directory + '/slow', exist_ok=True)
        with open(directory + '/slow/mv', 'w') as f:
            f.write(f'#!/bin/sh\nsleep 0.$(($$ * 7919 % 10))\nexec {shutil.which("mv")} "$@"\n')
        os.chmod(directory + '/slow/mv', 0o755)
        return {'PATH': directory + '/slow:' + os.environ['PATH']}

    def spoil(self, program, luck):
        """The executable from last time is kept if nothing has changed: but not when it is another file."""
        what = ['delete', 'replace', 'change', 'mode', 'leave', 'leave'][int(luck * 1009) % 6]
        if not os.path.exists(program):
            return
        self.count('executable: ' + what)
        if what == 'delete':
            os.remove(program)
        elif what == 'replace':                 # with the time of the old one
            t = os.stat(program).st_mtime_ns
            shutil.copy('/bin/true', program)
            os.utime(program, ns=(t, t))
        elif what == 'change':                  # of a byte in the middle, with the same size
            with open(program, 'r+b') as f:
                f.seek(os.path.getsize(program) // 2)
                b = f.read(1)
                f.seek(-1, 1)
                f.write(bytes([b[0] ^ 255]))
        elif what == 'mode':
            os.chmod(program, 0o644)

    def act(self, kind, luck, work, files, text, options):
        """What a step does besides changing the text."""
        compiled = [p for p in compiled_files(work) if p.endswith(('.o', '.interface'))]
        some = f'{work}/{compiled[int(luck * len(compiled))]}' if compiled else None
        if kind in ('touch', 'old'):
            for p in files:
                t = time.time() + (5 if kind == 'touch' else -10 ** 6)
                os.utime(f'{work}/{p}', (t, t))
        elif kind == 'lose' and some:
            os.remove(some)
        elif kind == 'damage' and some and some.endswith('.interface'):
            with open(some, 'w') as f:
                f.write('broken')
        elif kind in ('two', 'interrupt'):      # another compiler, for other options and headers, at the same time; or killed
            directory = os.path.dirname(work)
            other = [f"-DOPTION={text.state['option'] + 1}", options[1]]
            build = lambda options, name, seconds: self.tower(work, '-s', 'main.scm', '-o', '../' + name, *options, seconds=seconds, **self.slowly(directory))
            if kind == 'two':
                threads = [threading.Thread(target=build, args=(o, name, 600)) for o, name in ((options, 'one'), (other, 'two'))]
                for t in threads:
                    t.start()
                    time.sleep(luck)
                for t in threads:
                    t.join()
            else:
                write_files(directory + '/headers', text.headers(more=1))
                build(other, 'killed', .2 + 5 * luck)
                write_files(directory + '/headers', text.headers())


# ---- Reduction -------------------------------------------------------------------------------------

def smaller(states):
    """Projects with one thing less."""
    for k in range(len(states) - 1, -1, -1):
        if len(states) > 1:
            yield states[:k] + states[k + 1:]
    def everywhere(change):
        new = [(copy.deepcopy(s), a) for s, a in states]
        for s, _ in new:
            change(s)
        return new
    for i in range(len(states[0][0]['modules']) - 1):       # a module that only its own definitions need
        ours = {id for s, _ in states for id, d in s['defs'].items() if d['module'] == i}
        def without(s):
            for m in s['modules']:
                m['uses'].pop(i, None)
            for id in ours:
                s['defs'].pop(id, None)
        if any(i in m['uses'] for s, _ in states for m in s['modules']):
            yield everywhere(without)
    for c in {c for s, _ in states for c in s['checks']}:
        yield everywhere(lambda s: s['checks'].pop(c, None))
    yield everywhere(lambda s: s.update(end=['newline']))
    for id in {id for s, _ in states for id in s['defs']}:
        yield everywhere(lambda s: s['defs'].pop(id, None))
    for id in {id for s, _ in states for id in s['defs']}:       # simpler bodies: part of an expression for the whole
        for path in sorted({p for s, _ in states if id in s['defs'] for p in places(s['defs'][id]['forms'])}, key=len):
            def simplify(s):
                if id in s['defs'] and path in places(s['defs'][id]['forms']):
                    f = s['defs'][id]['forms']
                    for k in path[:-1]:
                        f = f[k]
                    f[path[-1]] = '2'
            yield everywhere(simplify)
    for key, value in ('comments', 0), ('after', 0), ('effect', 0), ('fill', []), ('exact', False), ('directory', ''):
        for i in range(len(states[0][0]['modules']) - 1):
            if any(s['modules'][i][key] != value for s, _ in states):
                yield everywhere(lambda s: s['modules'][i].update({key: value}))


def places(form, path=()):
    """Paths to calls in bodies."""
    found = []
    if isinstance(form, list):
        for k, f in enumerate(form):
            if isinstance(f, list) and len(path) >= 1 and k >= 2 - (len(path) > 1):
                found.append((*path, k))
            found += places(f, (*path, k))
    return found


def valid(states):
    """Everything that is mentioned is there."""
    for s, _ in states:
        known = set(s['defs'])
        forms = [d['forms'] for d in s['defs'].values()] + list(s['checks'].values()) + [s['end']]
        if any(id not in known for f in forms for id, _ in references(f)):
            return False
        for d in s['defs'].values():
            for id, _ in references(d['forms']):
                if s['defs'][id]['module'] not in (d['module'], *s['modules'][d['module']]['uses']):
                    return False
        main = len(s['modules']) - 1
        if any(s['defs'][id]['module'] not in (main, *s['modules'][main]['uses']) for f in [*s['checks'].values(), s['end']] for id, _ in references(f)):
            return False
        try:
            Text(s).files()
        except Clash:
            return False
    return True


def reduce(tester, states, what, directory, seconds=600):
    end, progress = time.monotonic() + seconds, True
    def fails(candidate):
        try:
            tester.check(candidate, directory, thorough=what.startswith(('not as', 'another result from', 'another result at', 'another result of', 'does not build from')))
        except Wrong as w:
            return w.what == what
        return False
    while progress and time.monotonic() < end:
        progress = False
        for candidate in smaller(states):
            if time.monotonic() > end:
                break
            if valid(candidate) and fails(candidate):
                states, progress = candidate, True
                break
    return states


def write_failure(states, directory, wrong):
    """The files of each step, and a script that builds one after the other."""
    shutil.rmtree(directory, ignore_errors=True)
    os.makedirs(directory)
    lines = ['#!/bin/sh', '# ' + wrong.what, '# usage: repeat.sh TREE', 'cd "$(dirname "$0")" && rm -rf work && mkdir work && cd work']
    for k, (state, action) in enumerate(states):
        write_files(f'{directory}/{k}', Text(state).files())
        write_files(f'{directory}/headers{k}', Text(state).headers())
        lines += [f"echo '== step {k}: {' '.join(map(str, (action or ['first'])[:2])).replace(chr(39), '')}'",
                  f"find . -name '*.scm' -delete; cp -r ../{k}/. . && rm -rf ../headers && cp -r ../headers{k} ../headers && \"$1/bin/tower\" -s main.scm -o program -DOPTION={state['option']} -I$PWD/../headers && ./program"]
    with open(directory + '/repeat.sh', 'w') as f:
        f.write('\n'.join(lines) + '\n')
    os.chmod(directory + '/repeat.sh', 0o755)
    with open(directory + '/what.txt', 'w') as f:
        f.write(f'{wrong.what}\n{wrong.details}\n')


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--tree', default=ROOT)
    p.add_argument('--first', type=int, default=0)
    p.add_argument('--count', type=int, default=20)
    p.add_argument('--only', help='these numbers: 0,10')
    p.add_argument('--steps', type=int, default=8)
    p.add_argument('--jobs', type=int, default=2)
    p.add_argument('--build', default=ROOT + '/build/projects')
    p.add_argument('--opt', default='-O2', help='for the C compiler; each value needs a compiled library')
    p.add_argument('--quick', action='store_true', help='for make check: do not compile the programs at once')
    p.add_argument('--no-reduce', action='store_true')
    p.add_argument('--kinds', default='', help='exactly these steps: header,number-used,number-included,later,options,two,...')
    p.add_argument('--without', default='', help='steps to leave out: header,options,two,interrupt,relative')
    p.add_argument('--show', type=int)
    options = p.parse_args()
    options.whole = not options.quick
    options.without = options.without.split(',')
    options.kinds = [k for k in options.kinds.split(',') if k]
    if options.show is not None:
        previous = {}
        for k, (state, action) in enumerate(Project(options.show, options.steps, options.without, options.kinds).states):
            print(f'==== step {k}: {action}')
            files = Text(state).files()
            for path, text in files.items():
                if previous.get(path) != text:
                    print(f'--- {path}\n{text}')
            previous = files
        return 0
    stop_all_on_signals()
    tester, build = Tester(options), os.path.abspath(options.build)

    def test(number):
        states = Project(number, options.steps, options.without, options.kinds).states
        directory = f'{build}/{number}'
        try:
            tester.check(states, directory)
            shutil.rmtree(directory, ignore_errors=True)
        except Wrong as w:
            return number, states, w
    failures = 0
    with ThreadPoolExecutor(options.jobs) as pool:
        numbers = [int(n) for n in options.only.split(',')] if options.only else range(options.first, options.first + options.count)
        for found in pool.map(test, numbers):
            if found:
                failures += 1
                number, states, w = found
                print(f'project {number}: {w.what}\n  {w.details}', flush=True)
                if not options.no_reduce and failures <= 5:
                    states = reduce(tester, states, w.what, f'{build}/{number}')
                    try:
                        tester.check(states, f'{build}/{number}')
                    except Wrong as last:
                        w = last
                    write_failure(states, f'{build}/failure-{number}', w)
                    print(f'  reduced: {build}/failure-{number}, {len(states)} steps\n  {w.details}', flush=True)
    counts = ', '.join(f'{n} {what}' for what, n in sorted(tester.counts.items()))
    print(f'projects {options.only or f"{options.first} to {options.first + options.count - 1}"}: {failures} wrong ({counts})')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
