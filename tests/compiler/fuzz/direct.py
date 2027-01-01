"""Random programs for direct functions (docs/DIRECT.md): procedures that call each other as a
tree, and everything that makes such a function stop. Like Generator, but the procedures call
nothing unknown: otherwise none of them would have a direct version.

Recursion ends by construction: the first argument is smaller in each call. There are few
calls in each body, and it starts small, so there are not too many of them.
"""
import random

NUMBERS = ['0', '1', '2', '3', '-1', '10', '255', '.5', '-1.5', '2.', '1e300', '1e-300', '1152921504606846975', '-1152921504606846976']
FLONUMS = ['0.', '-0.', '1.', '.5', '-1.5', '2.', '3.', '1e300', '-1e300', '1e-300', '1e200', '(/ 1. 0.)', '(/ -1. 0.)', '(- (/ 1. 0.) (/ 1. 0.))']
OTHERS = ["'()", "'a", '#f', "'(1 2)", '"s"']


class DirectGenerator:
    def __init__(self, number):
        self.rng = random.Random(f'direct {number}')
        self.fixnums = self.rng.random() < .5   # mostly: then functions run for long before they stop
        self.numbers = self.rng.random() < .7   # only: likewise
        self.flonums = random.Random(f'flonums {number}').random() < .4      # mostly: then parameters and results are doubles, src/doubles.scm
        if self.flonums:
            self.fixnums, self.numbers = False, self.rng.random() < .9
        # Only arithmetic: a parameter that is needed as a word anywhere is no double, and most would be, if a body had all that others have.
        self.pure = self.flonums and random.Random(f'pure {number}').random() < .7
        self.count = 0
        self.names = []

    def pick(self, l):
        return self.rng.choice(l)

    def chance(self, p):
        return self.rng.random() < p

    def fresh(self, base):
        self.count += 1
        return f'{base}{self.count}'

    def pure_expr(self, vars, depth):
        """Something that computes a flonum, if all its variables hold flonums."""
        e = lambda: self.pure_expr(vars, depth - 1)
        kind = self.rng.random()
        if depth <= 0 or kind < .1:
            return [self.pick('+-*'), self.atom(vars), self.pick(FLONUMS + ['n'])] if self.chance(.6) else self.pick(FLONUMS[:9])
        if self.calls > 0 and kind < .45:
            self.calls -= 1                     # an argument that is no flonum, now and then: a variable that is a fixnum, or a constant
            args = [e() if self.chance(.85) else self.pick(['n', 'n', '3', '1152921504606846975']) for _ in range(2)]
            return [self.pick(self.names), ['-', 'n', self.pick(['1', '1', '2'])]] + args
        if kind < .65:
            return [self.pick('+-*/'), e(), e()]
        if kind < .75:
            x = self.fresh('v')
            return ['let', [[x, e()]], self.pure_expr(vars + [x], depth - 1)]
        if kind < .9:
            if self.chance(.15):
                return ['if', ['fixnum?', self.pick(vars[1:])], '7', e()]
            return ['if', ['<', self.pick(vars[1:]), self.pick(vars[1:] + FLONUMS)], e(), e()]
        if self.calls > 0:
            self.calls -= 1
            m, x = self.fresh('m'), self.fresh('x')
            return ['let', [[m, ['-', 'n', '1']], [x, e()]], ['begin', self.pick([['vector-set!', 'store@', '1', x], ['vector-set!', 'visits@', '0', ['+', ['vector-ref', 'visits@', '0'], '1']]]),
                                                             [self.pick(self.names), m, e(), e()]]]
        return e()

    def constant(self):
        if self.flonums and self.chance(.96):
            return self.pick(FLONUMS)
        if self.fixnums and self.chance(.95):
            return self.pick(NUMBERS[:7])
        return self.pick(NUMBERS) if self.chance(.9) or self.numbers else self.pick(OTHERS)

    def atom(self, vars):
        return self.pick(vars) if self.chance(.75) else self.constant()

    def call(self, vars, depth):
        self.calls -= 1
        args = [self.expr(vars, depth - 1) for _ in range(2)]
        return [self.pick(self.names), ['-', 'n', self.pick(['1', '1', '1', '2'])]] + args

    def test(self, vars):
        x, y = self.atom(vars), self.atom(vars)
        if self.flonums and self.chance(.8):
            return ['<', self.pick([v for v in vars if v != 'n']), self.pick([y, self.constant()])]
        return self.pick([['fixnum?', x], ['pair?', x], ['eq?', x, "'a"], ['if', ['fixnum?', x], ['<', x, self.pick(['1', '5'])], '#f'], ['<', x, y], ['=', 'n', '2']])

    def expr(self, vars, depth, tail=False):
        """tail: may it be a loop's or procedure's next turn?"""
        e = lambda: self.expr(vars, depth - 1)
        if depth <= 0:
            return ['*', self.atom(vars), '1.'] if self.flonums and self.chance(.3) else self.atom(vars)
        kind = self.rng.random()
        if self.calls > 0 and kind < .3:
            return self.call(vars, depth)
        if kind < .5:
            op = self.pick(['+', '+', '-', '*', '/'] + (['quotient', 'remainder'] if self.fixnums else []))
            return [op, e(), self.pick(['1', '2', '7'])] if op in ('/', 'quotient', 'remainder') and self.chance(.98) else [op, e(), e()]
        if kind < .56 and not self.numbers:
            return self.pick([['cons', e(), e()], ['vector', e(), 'n', e()], ['list', e()]])
        if kind < .62:
            x = self.fresh('x')
            return ['let', [[x, e()]], ['if', ['pair?', x], ['car', x], x]]
        if kind < .72:
            x = self.fresh('v')
            return ['let', [[x, e()]], self.expr(vars + [x], depth - 1)]
        if kind < .84:
            return ['if', self.test(vars), e(), e()]
        if self.calls > 0 and kind < .92:       # effects must happen once: a call comes right after them, or else
            self.calls -= 1                     # the procedure has no direct version. Now and then it has none.
            m, x, i = self.fresh('m'), self.fresh('x'), self.pick(['0', '1', '2'])
            effect = self.pick([['vector-set!', 'store@', i, x], ['set!', 'global@', x],
                                ['let', [['old', ['vector-ref', 'visits@', i]]],
                                 ['if', ['fixnum?', 'old'], ['vector-set!', 'visits@', i, ['bitwise-and', ['wrap+', 'old', '1'], '65535']], '#f']]])
            after = e() if self.chance(.05) else [self.pick(self.names), m, self.atom(vars), self.atom(vars)]
            return ['let', [[m, ['-', 'n', '1']], [x, e()]], ['begin', effect, after]]
        if self.calls > 1:                      # each turn makes the calls again
            loop, i, acc = self.fresh('loop'), self.fresh('i'), self.fresh('acc')
            self.calls -= 1
            inner = vars + [i, acc]
            again = [loop, ['+', i, '1'], self.expr(inner, depth - 1)]
            if self.chance(.4):
                again = ['if', self.test(inner), again, self.pick([acc, [loop, ['+', i, '1'], self.atom(inner)]])]
            return ['let', loop, [[i, '0'], [acc, e()]], ['if', ['<', i, '3'], again, acc if self.numbers else ['cons', i, acc]]]
        return self.atom(vars)

    def case(self):
        self.names = [f'd{i}@' for i in range(self.pick([1, 1, 2, 3]))]
        forms = [['define', 'store@', ['vector', '0', '0', '0']], ['define', 'visits@', ['vector', '0', '0', '0']], ['define', 'global@', '0']]
        for name in self.names:
            self.calls = 3
            vars = ['n', 'a', 'b']
            if self.pure:
                body = self.pure_expr(vars, 4)
                while self.calls > 1:
                    body = ['+', self.pure_expr(vars, 2), body]
                self.calls = 0
                forms.append(['define', [name, 'n', 'a', 'b'], ['if', ['<', 'n', '1'], self.pure_expr(vars, 1), body]])
                continue
            body = self.expr(vars, 5)
            while self.calls > 1:               # at least two
                body = self.pick([['-' if self.numbers else 'cons', self.call(vars, 2), body], ['+', body, self.call(vars, 2)], ['let', [['a', body]], self.call(vars, 2)]])
            self.calls = 0
            forms.append(['define', [name, 'n', 'a', 'b'], ['if', ['<', 'n', '1'], self.expr(vars, 2), body]])
        # Deeper than the stack of C may get, with one of these at the end of it.
        last = [self.names[0], '2', 'a', 'n']
        deep = [['deep@', ['-', 'n', '1'], 'a'], ['deep@', '0', self.pick(['n', 'a'])]]
        forms.append(['define', ['deep@', 'n', 'a'], ['if', ['<', 'n', '1'], last, [self.pick(['+', '-', '+' if self.numbers else 'vector'])] + deep]])
        calls = []
        for _ in range(4):
            call = [self.pick(self.names), self.pick(['2', '3', '3']), self.constant(), self.constant()]
            if self.chance(.2):
                call = ['deep@', self.pick(['10', '3000', '20000']), self.constant()]
            calls.append(['attempt', ['lambda', [], call]])
        state = ['list', 'store@', 'visits@', 'global@']
        value = self.fresh('value')
        forms.append(['define', ['test@'], ['let*', [[f'{value}.{i}', c] for i, c in enumerate(calls)],
                                            ['list', state] + [f'{value}.{i}' for i in range(len(calls))]]])
        return forms
