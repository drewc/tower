/* Included by tools/count-checks after vm.h: the same macros, but each test that the generated code makes is counted. */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum check_kind { FIXNUM, FLONUM, PAIR_, VECTOR_, STRING_, RECORD_, SYMBOL_, CHAR_, PROCEDURE, INDEX, OVERFLOW, ARITY, POLL_, SPACE, UNBOUND_, KINDS,
                  BELOW = KINDS, ABOVE, LENGTH };            /* these are only facts */
struct check_site { int kind; const char *what, *where; unsigned long count, passed, variable, value; unsigned seen_a, seen_b; struct check_site *next; };
__attribute__((weak)) struct check_site *check_sites;
__attribute__((weak)) unsigned long check_activation, check_activations[1 << 16];

static word *const sp = 0;      /* for low-level procedures, which have none */
/* Between FRAME and the jump, sp is that of the callee; facts are about the caller. */
__attribute__((weak)) int check_pushed;
#define CALLER_SP  (sp + check_pushed)

/* What has been tested in this activation of the procedure: key -> set of kinds. It is a cache: what is overwritten
** is forgotten, so we find too few repetitions, not too many. The key is a value or a variable. What is known of a value
** holds for this turn of a loop and the next: the same small number will come back, but nobody can know that. What is
** known of a variable holds until it has another value. */
struct check_fact { unsigned long activation, key, kinds, valid; };          /* valid: the turn, or the value */
__attribute__((weak)) struct check_fact check_facts[1 << 20];
__attribute__((weak)) unsigned long check_turn = 1;
static inline unsigned long check_hash(unsigned long x) { x ^= x >> 31; x *= 0x9E3779B97F4A7C15; return x ^ x >> 29; }
static struct check_fact *check_fact(word *sp, unsigned long key)
{
    unsigned long a = check_activations[(uintptr_t)sp >> 3 & 0xFFFF];
    struct check_fact *f = &check_facts[check_hash(key + a * 0xD6E8FEB86659FD93) & 0xFFFFF];
    if (f->activation != a || f->key != key) *f = (struct check_fact){ a, key, 0, 0 };
    return f;
}
static struct check_fact *check_value(word *sp, word w)
{
    struct check_fact *f = check_fact(sp, check_hash(w));
    if (f->valid + 1 < check_turn) f->kinds = 0;
    f->valid = check_turn;
    return f;
}
static unsigned long check_known(word *sp, word w, unsigned long kinds) { return check_value(sp, w)->kinds & kinds; }
static void check_learn(word *sp, word w, unsigned long kinds) { check_value(sp, w)->kinds |= kinds; }
static unsigned long check_name(const char *s) { unsigned long h = 7; while (*s) h = h * 1000003 + (unsigned char)*s++; return h; }
static bool check_known_as(word *sp, const char *name, word w, unsigned long kind)
{
    struct check_fact *f = check_fact(sp, check_name(name));
    if (f->valid != w) f->kinds = 0, f->valid = w;
    bool known = f->kinds & kind;
    f->kinds |= kind;
    return known;
}

/* The type of a word, as one bit: those of tools/count-checks. */
static unsigned check_type(word w)
{
    if (IS_FLONUM_WORD(w)) return 1 << 3;
    if (HAS_TAG(w, TAG_FIXNUM)) return 1 << 0;
    if (HAS_TAG(w, TAG_PAIR)) return 1 << 4;
    if (HAS_TAG(w, TAG_CONSTANT)) return LOW_BYTE(w) == CHAR_BYTE ? 1 << 8 : w == NIL ? 1 << 5 : w == FALSE ? 1 << 10 : w == TRUE ? 1 << 11 : 1 << 12;
    if (!HAS_TAG(w, TAG_OBJECT)) return 1 << 15;
    switch (KIND_BYTE(w) & 0x1F) {
    case KIND_BIGNUM: case KIND_NEGATIVE: return 1 << 1;
    case KIND_RATIO: return 1 << 2;
    case KIND_FLONUM: return 1 << 3;
    case KIND_STRING: return 1 << 6;
    case KIND_SYMBOL: return 1 << 7;
    case KIND_VECTOR: return 1 << 9;
    case KIND_RECORD: return 1 << 13;
    case KIND_CLOSURE: return 1 << 14;
    default: return 1 << 15;
    }
}

/* A test of kind k on the words a and b, which may be the same; result: did they pass? */
static void check(struct check_site *s, word *sp, word a, const char *an, bool ac, word b, const char *bn, bool bc, bool passed)
{
    unsigned long bit = 1ul << s->kind;
    if (s->kind < INDEX && ac && bc) return;                 /* gcc makes no test */
    if (!s->count++) s->next = check_sites, check_sites = s;
    s->passed += passed;
    if (s->kind < INDEX) s->seen_a |= check_type(a), s->seen_b |= check_type(b);
    if (s->kind < INDEX && passed) {
        bool va = ac || check_known_as(sp, an, a, bit), vb = bc || check_known_as(sp, bn, b, bit);
        if (va && vb) s->variable++;
        if ((va || check_known(sp, a, bit)) && (vb || check_known(sp, b, bit))) s->value++;
        if (!ac) check_learn(sp, a, bit);
        if (!bc) check_learn(sp, b, bit);
    }
}
#define SITE(k, text)  static struct check_site s_ = { .kind = k, .what = text, .where = CHECK_WHERE }
#define CONSTANT_(x)   __builtin_constant_p(x)
#define CHECK2(k, what, a, b, test) \
    __extension__({ SITE(k, what); bool c_ = (test); check(&s_, CALLER_SP, a, #a, CONSTANT_(a), b, #b, CONSTANT_(b), c_); c_; })
#define CHECK1(k, what, a, test) \
    __extension__({ SITE(k, what); bool c_ = (test); check(&s_, CALLER_SP, a, #a, CONSTANT_(a), a, #a, CONSTANT_(a), c_); c_; })
#define COUNT_(k, what, test)  __extension__({ SITE(k, what); check(&s_, CALLER_SP, 0, "", 1, 0, "", 1, 0); (test); })

#undef IS_FIXNUM
#undef BOTH_FIXNUMS
#undef IS_FLONUM
#undef BOTH_FLONUMS
#undef IS_PAIR
#undef IS_VECTOR
#undef IS_STRING
#undef IS_RECORD
#undef IS_SYMBOL
#undef IS_CHAR
#undef IS_CLOSURE
#define IS_FIXNUM(w)        CHECK1(FIXNUM, #w, w, HAS_TAG(w, TAG_FIXNUM))
#define BOTH_FIXNUMS(a, b)  CHECK2(FIXNUM, #a ", " #b, a, b, (((a) | (b)) & TAG_MASK) == 0)
#define IS_FLONUM(w)        CHECK1(FLONUM, #w, w, IS_FLONUM_WORD(w) || IS_FLONUM_BOX(w))
#define BOTH_FLONUMS(a, b)  CHECK2(FLONUM, #a ", " #b, a, b, IS_FLONUM_WORD(a) && IS_FLONUM_WORD(b))
#define IS_PAIR(w)          CHECK1(PAIR_, #w, w, HAS_TAG(w, TAG_PAIR))
#define IS_VECTOR(w)        CHECK1(VECTOR_, #w, w, HAS_KIND(w, KIND_VECTOR))
#define IS_STRING(w)        CHECK1(STRING_, #w, w, HAS_KIND(w, KIND_STRING))
#define IS_RECORD(w)        CHECK1(RECORD_, #w, w, HAS_KIND(w, KIND_RECORD))
#define IS_SYMBOL(w)        CHECK1(SYMBOL_, #w, w, HAS_KIND(w, KIND_SYMBOL))
#define IS_CHAR(w)          CHECK1(CHAR_, #w, w, LOW_BYTE(w) == CHAR_BYTE)
#define IS_CLOSURE(w)       CHECK1(PROCEDURE, #w, w, HAS_TAG(w, TAG_OBJECT) && (KIND_BYTE(w) & 0x1F) == KIND_CLOSURE)

/* Generic operations: the usual ones pass their arguments on by other names. */
#undef ARITHMETIC
#define ARITHMETIC(x, a, b, OVERFLOWS, operator, ...)                     \
    do {                                                                  \
        word a_ = (a), b_ = (b), r_;                                      \
        if (BOTH_FIXNUMS(a, b)) { if (OVERFLOWS(a, b, &r_)) __VA_ARGS__; } \
        else { double p_, q_; TWO_DOUBLES(p_, q_, a, b, __VA_ARGS__); r_ = FLO(p_ operator q_); check_learn(CALLER_SP, r_, 1 << FLONUM); } \
        x = r_;                                                           \
    } while (0)
#undef ARITHMETIC_DOUBLE
#define ARITHMETIC_DOUBLE(x, a, b, GENERIC, operator, ...)                \
    do {                                                                  \
        word v_ = (a), w_ = (b);                                          \
        if (BOTH_FLONUMS(a, b)) x = flonum_decode(v_) operator flonum_decode(w_); \
        else { word n_; GENERIC(n_, a, b, __VA_ARGS__); x = number_value(n_); } \
    } while (0)
#undef DIRECT_ARITHMETIC
#define DIRECT_ARITHMETIC(x, a, b, OVERFLOWS, stop) \
    do { word r_; if (!BOTH_FIXNUMS(a, b) || OVERFLOWS(a, b, &r_)) stop; x = r_; } while (0)
#undef COMPARE
#define COMPARE(c, a, operator, b, ...)                                   \
    do {                                                                  \
        word a_ = (a), b_ = (b);                                          \
        if (BOTH_FIXNUMS(a, b)) c = COMPARED(a, operator, b);             \
        else { double p_, q_; TWO_DOUBLES(p_, q_, a, b, __VA_ARGS__); c = p_ operator q_; } \
    } while (0)
#undef DIRECT_COMPARE
#define DIRECT_COMPARE(c, a, operator, b, stop) \
    do { if (!BOTH_FIXNUMS(a, b)) stop; c = COMPARED(a, operator, b); } while (0)
#undef TO_DOUBLE
#define TO_DOUBLE(d, w, ...)                                              \
    do {                                                                  \
        word w_ = (w);                                                    \
        if (CHECK1(FLONUM, #w, w, IS_FLONUM_WORD(w_))) d = flonum_decode(w_); \
        else if (rt_is_number(w_)) d = number_value(w_);                  \
        else __VA_ARGS__;                                                 \
    } while (0)

/* (sword)a < (sword)b becomes COMPARED(a, <, b). A fixnum below another is not the largest one. */
#define COMPARED(a, operator, b) check_compared(CALLER_SP, a, b, (sword)(a) operator (sword)(b))
static bool check_compared(word *sp, word a, word b, bool result)
{
    if ((sword)a < (sword)b) { check_learn(sp, a, 1ul << BELOW); check_learn(sp, b, 1ul << ABOVE); check_learn(sp, a * 31 + b, 1ul << LENGTH); }
    if ((sword)a > (sword)b) { check_learn(sp, a, 1ul << ABOVE); check_learn(sp, b, 1ul << BELOW); check_learn(sp, b * 31 + a, 1ul << LENGTH); }
    return result;
}

/* An index is known to be right if it has been compared with the length, or used before for the same object. */
static bool check_index(struct check_site *s, word *sp, word w, word i, word length)
{
    bool ok = i < length;
    check(s, sp, 0, "", 1, 0, "", 1, 0);
    if (check_known(sp, i * 31 + length, 1ul << LENGTH)) s->value++;
    check_learn(sp, i * 31 + length, 1ul << LENGTH);
    return ok;
}
#undef INDEX_OK
#define INDEX_OK(w, i)  (IS_FIXNUM(i) && INDEX_BELOW(w, i, HEADER_COUNT_FIX(HEADER_OF(w))))
/* Once a global variable has a value, it always has one. */
static bool check_unbound(struct check_site *s, word *sp, const char *name, bool unbound)
{
    check(s, sp, 0, "", 1, 0, "", 1, !unbound);
    if (check_known_as(sp, name, 1, 1ul << UNBOUND_)) s->variable++, s->value++;
    return unbound;
}
#define UNBOUND_GLOBAL(name)  __extension__({ SITE(UNBOUND_, #name); check_unbound(&s_, CALLER_SP, #name, GLOBAL(name) == UNBOUND); })
#define INDEX_BELOW(w, i, length)  __extension__({ SITE(INDEX, #w ", " #i); check_index(&s_, CALLER_SP, w, i, length); })

/* One needs no test for overflow if the other operand is a small constant and it has been compared with a fixnum
** on the right side. */
#define SMALL_(x)  (CONSTANT_(x) && (sword)(x) > -8000 && (sword)(x) < 8000)
static bool check_overflow(struct check_site *s, word *sp, bool overflow, word r, bool easy)
{
    check(s, sp, 0, "", 1, 0, "", 1, 0);
    if (easy) s->value++;
    if (!overflow) check_learn(sp, r, 1 << FIXNUM);
    return overflow;
}
#define KNOWN_SIDE(x, up)  (check_known(CALLER_SP, x, 1ul << ((up) ? BELOW : ABOVE)) != 0)
#define OVERFLOW_(what, a, b, r, builtin, easy) \
    __extension__({ SITE(OVERFLOW, what); word o_; bool f_ = builtin; *(r) = o_; check_overflow(&s_, CALLER_SP, f_, o_, easy); })
#undef FIX_ADD_OVERFLOWS
#undef FIX_SUB_OVERFLOWS
#undef FIX_MUL_OVERFLOWS
#define FIX_ADD_OVERFLOWS(a, b, r)  OVERFLOW_(#a " + " #b, a, b, r, __builtin_add_overflow((sword)(a), (sword)(b), (sword *)&o_), \
    SMALL_(b) ? KNOWN_SIDE(a, (sword)(b) > 0) : SMALL_(a) && KNOWN_SIDE(b, (sword)(a) > 0))
#define FIX_SUB_OVERFLOWS(a, b, r)  OVERFLOW_(#a " - " #b, a, b, r, __builtin_sub_overflow((sword)(a), (sword)(b), (sword *)&o_), \
    SMALL_(b) && KNOWN_SIDE(a, (sword)(b) < 0))
#define FIX_MUL_OVERFLOWS(a, b, r)  OVERFLOW_(#a " * " #b, a, b, r, __builtin_mul_overflow(UNFIX(a), (sword)(b), (sword *)&o_), 0)

#undef CHECKED
#define CHECKED(name, n)                                                  \
    SEGMENT(name##_checked) {                                             \
        if (COUNT_(ARITY, #name, vm.argc != (n))) FORWARD(rt_wrong_arguments); \
        FORWARD(name);                                                    \
    }
#undef SPACE_FOR
#undef NO_INTERRUPT
#undef STACK_LEFT
#undef HEAP_LEFT
#define SPACE_FOR(words)  (check_turn++, COUNT_(POLL_, "space for " #words, ENOUGH(words)))          /* a turn of a loop */
#define NO_INTERRUPT      (check_turn++, COUNT_(POLL_, "interrupt", __atomic_load_n(&vm.reserve, __ATOMIC_RELAXED) == RESERVE_BYTES))
#define STACK_LEFT        COUNT_(SPACE, "stack", STACK_ENOUGH)
#define HEAP_LEFT(words)  COUNT_(SPACE, "heap", HEAP_ENOUGH(words))

#undef FRAME
#define FRAME(n, back)   (sp -= (n) + 1, CHECK_SPACE(), sp[0] = CODE(back), check_pushed = (n) + 1)
#undef JUMP0
#undef JUMP1
#undef JUMP2
#undef JUMP3
#ifdef TOWER_TRAMPOLINE
#define JUMP0(f, S)           do { check_pushed = 0; return tower_jump((void *)(f), sp, hp, (S), NOTHING, NOTHING, NOTHING); } while (0)
#define JUMP1(f, S, a)        do { check_pushed = 0; word j1_ = (a); return tower_jump((void *)(f), sp, hp, (S), j1_, NOTHING, NOTHING); } while (0)
#define JUMP2(f, S, a, b)     do { check_pushed = 0; word j1_ = (a), j2_ = (b); return tower_jump((void *)(f), sp, hp, (S), j1_, j2_, NOTHING); } while (0)
#define JUMP3(f, S, a, b, c)  do { check_pushed = 0; word j1_ = (a), j2_ = (b), j3_ = (c); return tower_jump((void *)(f), sp, hp, (S), j1_, j2_, j3_); } while (0)
#else
#define JUMP0(f, S)           do { check_pushed = 0; GOTO f(sp, hp, S, NOTHING, NOTHING, NOTHING); } while (0)
#define JUMP1(f, S, a)        do { check_pushed = 0; GOTO f(sp, hp, S, a, NOTHING, NOTHING); } while (0)
#define JUMP2(f, S, a, b)     do { check_pushed = 0; GOTO f(sp, hp, S, a, b, NOTHING); } while (0)
#define JUMP3(f, S, a, b, c)  do { check_pushed = 0; GOTO f(sp, hp, S, a, b, c); } while (0)
#endif

/* At the start of a procedure. */
#define NEW_ACTIVATION  (check_activations[(uintptr_t)sp >> 3 & 0xFFFF] = ++check_activation)

/* At the end: kind, count, passed, repeated (same variable), repeated (same value), types seen, what, where. */
__attribute__((weak)) void check_show(void)
{
    static const char *names[] = { "fixnum", "flonum", "pair", "vector", "string", "record", "symbol", "char", "procedure",
                                   "index", "overflow", "arity", "poll", "space", "unbound" };
    const char *path = getenv("CHECKS");
    FILE *f = path ? fopen(path, "w") : stderr;
    for (struct check_site *s = check_sites; s; s = s->next)
        fprintf(f, "%s\t%lu\t%lu\t%lu\t%lu\t%u\t%u\t%s\t%s\n", names[s->kind], s->count, s->passed, s->variable, s->value, s->seen_a, s->seen_b, s->what, s->where);
    if (path) fclose(f);
}

/* A run that takes too long is ended with SIGTERM: what it has done so far counts. */
#include <signal.h>
#include <unistd.h>
static void check_stop(int signal) { check_show(); _Exit(128 + signal); }
__attribute__((constructor)) static void check_start(void) { signal(SIGTERM, check_stop); }
