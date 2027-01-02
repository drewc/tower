/*
** seed.c - the root of the bootstrap
** ==================================
**
**     seed program.scm arg...
**
** A small implementation of the language of docs/LANGUAGE.md, whose only job
** is to run our compiler once. Top-level forms are processed one at a time:
**
**     text --read--> S-expression --compile--> bytecode --run--> effects
**
** Macros are expanded during `compile`, so each is expanded exactly once.
**
** The parts, in order:
**
**     1. Errors             5. Instructions
**     2. Memory and GC      6. Compiler
**     3. Symbols, strings   7. Virtual machine
**     4. Reader             8. Top level
**
** Two ideas shape everything:
**
** ONE EXPLICIT STACK. The reader, the compiler and the virtual machine keep
** their pending work on the same growable stack of tagged words, never on the
** C stack. So nesting is limited only by memory, and the GC finds all its roots
** by scanning one array.
**
** THE GC RUNS ONLY WHERE WE SAY SO. alloc() never collects. Code that is about
** to allocate first calls reserve(n), which guarantees n words, and may move
** everything. The rule for C code is thus: *no C variable holds a heap value
** across a reserve() or a run()*. Set SEED_GC_STRESS=0 in the environment to
** collect at every reserve(), and to verify that no reservation is too small;
** SEED_GC_STRESS=n to collect every n words or so.
*/
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#include "../runtime/c/word.h"
#include "../runtime/c/compat.h"
static char **own_arguments;


/* ======================================================================== */
/* 1. Errors                                                                */
/* ======================================================================== */

#define EXIT_ERROR 70

/* The source text being read. Files nest, because of (include "file"). */
static struct source {
    const unsigned char *p, *end;       /* what remains to be read */
    int file;                           /* index in file_names */
    int line;                           /* of p */
    int form_line;                      /* where the current top-level form starts */
} in;

static char **file_names;               /* never freed: procedures refer to them */
static int file_count;

#define FILE_NAME (file_count ? file_names[in.file] : "seed")

static void print(word w, int depth);

/* Out of memory, or a broken invariant: nothing can be said about the program. */
static _Noreturn void die(const char *message)
{
    fprintf(stderr, "seed: %s\n", message);
    exit(EXIT_ERROR);
}

static _Noreturn void read_error(int line, const char *message)
{
    fprintf(stderr, "%s:%d: %s\n", FILE_NAME, line, message);
    exit(EXIT_ERROR);
}

static _Noreturn void syntax_error(const char *message, word form)
{
    fprintf(stderr, "%s:%d: %s: ", FILE_NAME, in.form_line, message);
    print(form, 0);
    fprintf(stderr, "\n");
    exit(EXIT_ERROR);
}

static void *checked(void *p)
{
    if (!p) die("out of memory");
    return p;
}

/* Make room for one more element in a C array that doubles when full. */
#define GROW(array, count, capacity)                                         \
    do {                                                                     \
        if ((count) == (capacity)) {                                         \
            (capacity) = (capacity) ? 2 * (capacity) : 256;                  \
            (array) = checked(realloc((array), (capacity) * sizeof *(array))); \
        }                                                                    \
    } while (0)


/* ======================================================================== */
/* 2. Memory                                                                */
/* ======================================================================== */

/* ---- The stack: grows up, and moves when it grows ----------------------- */

#define STACK_SLACK  16                       /* always free above the checked depth */
#define STACK_LIMIT  ((size_t)1 << 29)        /* 4 GB: surely an infinite recursion */

static word *stack, *stack_end;
static word *stack_top;                       /* first free word */

static void backtrace(void);

static void grow_stack(size_t need)
{
    size_t top = stack_top - stack, size = 2 * (stack_end - stack);
    while (size < top + need + STACK_SLACK) size = size ? 2 * size : 1024;
    if (size > STACK_LIMIT) {
        fputs("error: stack overflow (infinite recursion?)", stderr);
        backtrace();
        exit(EXIT_ERROR);
    }
    stack = checked(realloc(stack, size * sizeof(word)));
    stack_end = stack + size;
    stack_top = stack + top;
}

static void push(word w)
{
    if (stack_end - stack_top <= STACK_SLACK) grow_stack(1);
    *stack_top++ = w;
}

static word pop(void) { return *--stack_top; }

/* ---- Other roots -------------------------------------------------------- */

static word *constants;                       /* constants and symbols used by the code */
static int   constant_count, constant_capacity;

static word *symbols;                         /* hash table; 0 marks a free entry */
static size_t symbol_count, symbol_capacity;

static word macros = NIL;                     /* ((name . procedure or #f) ...) */
static word arguments = NIL;                  /* the value of (command-line) */
static word dynamic = NIL;                    /* see (%dynamic) */
static word fn = FALSE, scope = NIL;          /* compiler state, see part 6 */

/* ---- The heap: a copying collector (Cheney 1970) ------------------------ */

#define MIN_ROOM ((size_t)1 << 17)            /* at least 1 MB between collections */

static word *heap, *hp, *heap_end;
static long  gc_stress = -1;                  /* testing: if >= 0, replaces MIN_ROOM */

/* Move the object w points to, unless that is done already; return its new address.
** Anything that is not a pointer is returned as is. */
static word forward(word w)
{
    word *from, *to = hp, size;
    if (IS_PAIR(w)) {
        if (CAR(w) == MOVED) return CDR(w);
        from = UNTAG_PTR(w, TAG_PAIR);
        size = PAIR_WORDS;
        hp += size;
        to[0] = from[0];
        to[1] = from[1];
        CAR(w) = MOVED;
        return CDR(w) = TAG_PTR(to, TAG_PAIR);
    }
    if (HAS_TAG(w, TAG_OBJECT)) {
        /* An object may be a header and nothing else, like #(). So the new
        ** address goes in the header itself: it cannot be mistaken for one. */
        if (!IS_HEADER(HEADER_OF(w))) return HEADER_OF(w);
        from = UNTAG_PTR(w, TAG_OBJECT);
        size = OBJECT_WORDS(*from);
        hp += size;
        memcpy(to, from, size * sizeof(word));
        return HEADER_OF(w) = TAG_PTR(to, TAG_OBJECT);
    }
    return w;
}

/* Copy what is reachable to a new heap that has room for `need` more words. */
static void collect(size_t need)
{
    size_t used = hp - heap, stack_words = stack_top - stack;
    word *old = heap;

    /* Each collection costs about live + stack_words. Allocating at least as
    ** much before the next one makes the cost per allocated word constant. */
    size_t room = MIN_ROOM;
    if (room < used) room = used;
    if (room < stack_words) room = stack_words;
    if (gc_stress >= 0) room = gc_stress;
    /* The pages we never touch cost nothing. */
    heap = hp = checked(malloc((used + need + room + 1) * sizeof(word)));

    for (word *p = stack; p < stack_top; p++) *p = forward(*p);
    for (int i = 0; i < constant_count; i++) constants[i] = forward(constants[i]);
    for (size_t i = 0; i < symbol_capacity; i++) symbols[i] = forward(symbols[i]);
    macros = forward(macros);
    arguments = forward(arguments);
    dynamic = forward(dynamic);
    fn = forward(fn);
    scope = forward(scope);

    /* Between scan and hp are objects whose fields still point to the old heap.
    ** Headers need no special case, being constants, except to skip raw data. */
    for (word *scan = heap; scan < hp; ) {
        if (IS_HEADER(*scan) && HEADER_KIND(*scan) >= KIND_RAW) scan += OBJECT_WORDS(*scan);
        else { *scan = forward(*scan); scan++; }
    }
    free(old);

    size_t live = hp - heap;
    if (gc_stress < 0) {
        room = live > stack_words ? live : stack_words;
        if (room < MIN_ROOM) room = MIN_ROOM;
    }
    heap_end = hp + need + room;
}

#define MAX_COUNT ((sword)1 << 40)            /* of the fields of an object: no memory is larger */

/* Guarantee that the next n words can be allocated. EVERYTHING MAY MOVE. */
static void reserve(size_t n)
{
    if ((size_t)(heap_end - hp) < n || gc_stress == 0) collect(n);
}

/* The same, keeping the C variable *x up to date. */
static void reserve_keeping(size_t n, word *x)
{
    push(*x);
    reserve(n);
    *x = pop();
}

/* Take n words from those reserved. Never moves anything. */
static inline word *alloc(size_t n)
{
    word *p = hp;
    if ((size_t)(heap_end - hp) < n) die("internal error: reservation too small");
    hp += n;
    return p;
}

static inline word cons(word a, word d)
{
    word *p = alloc(PAIR_WORDS);
    p[0] = a;
    p[1] = d;
    return TAG_PTR(p, TAG_PAIR);
}

/* An object of n fields, which the caller must fill in at once. */
static inline word object(int kind, size_t n)
{
    word *p = alloc(1 + n);
    p[0] = HEADER(kind, n);
    return TAG_PTR(p, TAG_OBJECT);
}

static inline word cell(word value)
{
    word c = object(KIND_CELL, 1);
    CELL_VALUE(c) = value;
    return c;
}

/* Reserve FLONUM_WORDS before. */
static inline word flonum(double d)
{
    word w = flonum_encode(d);
    if (IS_FLONUM_WORD(w)) return w;
    w = object(KIND_FLONUM, 1);
    FLONUM_BOX_BITS(w) = double_to_bits(d);
    return w;
}

/* Length of a proper list, -1 for anything else. */
static long length(word list)
{
    long n = 0;
    for (; IS_PAIR(list); list = CDR(list)) n++;
    return list == NIL ? n : -1;
}

static word reverse(word list)                /* in place */
{
    word done = NIL;
    while (list != NIL) {
        word next = CDR(list);
        CDR(list) = done;
        done = list;
        list = next;
    }
    return done;
}


/* ======================================================================== */
/* 3. Strings and symbols                                                   */
/* ======================================================================== */

#define STRING_WORDS(n)  (1 + BYTES_TO_WORDS(n))
#define SYMBOL_WORDS     (1 + SYMBOL_FIELDS)

/* Reserve STRING_WORDS(n) before. The bytes are not initialized. */
static word new_string(size_t n)
{
    word *p = alloc(STRING_WORDS(n));
    if (n > 0) p[STRING_WORDS(n) - 1] = 0;    /* the padding */
    p[0] = HEADER(KIND_STRING, n);
    return TAG_PTR(p, TAG_OBJECT);
}

static word make_string(const void *bytes, size_t n)
{
    word s = new_string(n);
    if (n > 0) memcpy(STRING_BYTES(s), bytes, n);
    return s;
}

static int strings_equal(word a, word b)
{
    return STRING_LENGTH(a) == STRING_LENGTH(b)
        && memcmp(STRING_BYTES(a), STRING_BYTES(b), STRING_LENGTH(a)) == 0;
}

/* 64-bit wrapping arithmetic, then keep 60 bits: the same as wrapping at 61. As in lib/low.scm. */
static word hash_bytes(const unsigned char *bytes, size_t n)
{
    word h = 5381;
    for (size_t i = 0; i < n; i++) h = (h ^ bytes[i]) * 0x9E3779B97F4A7C5;
    h &= ((word)1 << 60) - 1;
    return FIX(h ^ h >> 30);
}

/* A new symbol, not in the table. Reserve SYMBOL_WORDS + STRING_WORDS(n) before. */
static word make_symbol(const unsigned char *bytes, size_t n)
{
    word name = make_string(bytes, n), s = object(KIND_SYMBOL, SYMBOL_FIELDS);
    SYMBOL_VALUE(s) = UNBOUND;
    SYMBOL_NAME(s) = name;
    SYMBOL_HASH(s) = hash_bytes(bytes, n);
    return s;
}

/* Where the symbol with this name is, or should go. Linear probing. */
static word *symbol_entry(const unsigned char *bytes, size_t n, word hash)
{
    size_t i = UNFIX(hash) & (symbol_capacity - 1);
    for (;; i = (i + 1) & (symbol_capacity - 1)) {
        word s = symbols[i];
        if (!s || (SYMBOL_HASH(s) == hash && STRING_LENGTH(SYMBOL_NAME(s)) == n
                   && memcmp(STRING_BYTES(SYMBOL_NAME(s)), bytes, n) == 0))
            return &symbols[i];
    }
}

/* The symbol with this name. Same reservation as make_symbol. */
static word intern(const unsigned char *bytes, size_t n)
{
    if (2 * symbol_count >= symbol_capacity) {
        size_t old_capacity = symbol_capacity;
        word *old = symbols;
        symbol_capacity = old_capacity ? 2 * old_capacity : 1024;
        symbols = checked(calloc(symbol_capacity, sizeof(word)));
        for (size_t i = 0; i < old_capacity; i++)
            if (old[i])
                *symbol_entry(STRING_BYTES(SYMBOL_NAME(old[i])),
                              STRING_LENGTH(SYMBOL_NAME(old[i])), SYMBOL_HASH(old[i])) = old[i];
        free(old);
    }
    word *entry = symbol_entry(bytes, n, hash_bytes(bytes, n));
    if (!*entry) {
        *entry = make_symbol(bytes, n);
        symbol_count++;
    }
    return *entry;
}

/* ---- Printing, for error messages only ----------------------------------- */

#define PRINT_DEPTH   4                       /* also protects from cycles */
#define PRINT_LENGTH  12

static void print_bytes(word s) { fwrite(STRING_BYTES(s), 1, STRING_LENGTH(s), stderr); }

static void print_double(double d)
{
    char s[40];
    int digits = 15;                          /* the fewest that read back the same */
    do snprintf(s, sizeof s, "%.*g", digits, d); while (strtod(s, NULL) != d && ++digits <= 17);
    if (isnan(d)) strcpy(s, "+nan.0");
    else if (isinf(d)) strcpy(s, d > 0 ? "+inf.0" : "-inf.0");
    else if (!strpbrk(s, ".e")) strcat(s, ".0");
    fputs(s, stderr);
}

static void print_procedure(word f);

static void print(word w, int depth)
{
    int n = 0;
    if (IS_FIXNUM(w))            fprintf(stderr, "%lld", (long long)UNFIX(w));
    else if (IS_FLONUM(w))       print_double(flonum_value(w));
    else if (w == FALSE)         fputs("#f", stderr);
    else if (w == TRUE)          fputs("#t", stderr);
    else if (w == NIL)           fputs("()", stderr);
    else if (w == VOID)          fputs("#<void>", stderr);
    else if (w == EOFVAL)        fputs("#<eof>", stderr);
    else if (IS_CHAR(w)) {
        int c = CHAR_CODE(w);
        fprintf(stderr, c > 32 && c < 127 ? "#\\%c" : "#\\x%x", c);
    }
    else if (IS_SYMBOL(w))       print_bytes(SYMBOL_NAME(w));
    else if (IS_STRING(w))       { fputc('"', stderr); print_bytes(w); fputc('"', stderr); }
    else if (IS_CLOSURE(w))      print_procedure(w);
    else if (IS_CONTINUATION(w)) fputs("#<continuation>", stderr);
    else if (depth == PRINT_DEPTH) fputs("...", stderr);
    else if (IS_PAIR(w)) {
        fputc('(', stderr);
        for (; IS_PAIR(w); w = CDR(w)) {
            if (n++) fputc(' ', stderr);
            if (n > PRINT_LENGTH) { fputs("...", stderr); w = NIL; break; }
            print(CAR(w), depth + 1);
        }
        if (w != NIL) { fputs(" . ", stderr); print(w, depth + 1); }
        fputc(')', stderr);
    }
    else if (IS_VECTOR(w) || IS_RECORD(w)) {
        fputs(IS_VECTOR(w) ? "#(" : "#<record ", stderr);
        for (word i = 0; i < COUNT_OF(w); i++) {
            if (n++) fputc(' ', stderr);
            if (n > PRINT_LENGTH) { fputs("...", stderr); break; }
            print(VECTOR_REF(w, i), depth + 1);
        }
        fputc(IS_VECTOR(w) ? ')' : '>', stderr);
    }
    else fprintf(stderr, "#<%llx>", (unsigned long long)w);
}


/* ======================================================================== */
/* 4. Reader                                                                */
/* ======================================================================== */

static int is_space(int c)     { return c == ' ' || (c >= '\t' && c <= '\r'); }
static int is_digit(int c)     { return c >= '0' && c <= '9'; }
static int is_delimiter(int c) { return is_space(c) || (c && strchr("()[]\";'", c)); }

static int hex_digit(int c)
{
    if (is_digit(c)) return c - '0';
    c |= 0x20;                                /* to lower case */
    return c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

#define AT_END      (in.p == in.end)
#define LOOKING_AT(c1, c2)  (in.end - in.p >= 2 && in.p[0] == (c1) && in.p[1] == (c2))

/* Skip white space and comments, except datum comments. */
static void skip_blanks(void)
{
    for (; !AT_END; in.p++) {
        if (*in.p == ';') {
            while (!AT_END && *in.p != '\n') in.p++;
            if (AT_END) return;
        }
        else if (LOOKING_AT('#', '|')) {
            int start = in.line, nesting = 0;
            do {
                if (in.end - in.p < 2) read_error(start, "unterminated #| comment");
                if (LOOKING_AT('#', '|'))      { nesting++; in.p += 2; }
                else if (LOOKING_AT('|', '#')) { nesting--; in.p += 2; }
                else if (*in.p++ == '\n')      in.line++;
            } while (nesting);
            in.p--;                           /* undone by the for */
            continue;
        }
        else if (!is_space(*in.p)) return;
        if (*in.p == '\n') in.line++;
    }
}

/*
** Tokens are pieces of the source text: `t`, of length n. The text is followed
** by a 0 byte, so it is safe to look at t[n].
*/

/* Integer in the given base, or FALSE if the token is not one. */
static word parse_integer(const unsigned char *t, size_t n, int base)
{
    size_t i = n > 0 && (t[0] == '-' || t[0] == '+');
    sword value = 0;
    int fits = 1;
    if (i == n) return FALSE;
    for (; i < n; i++) {
        int d = hex_digit(t[i]);
        if (d < 0 || d >= base) return FALSE;
        /* Accumulate negatively: there is one more negative number. */
        fits = fits && value >= (FIX_MIN + d) / base;
        if (fits) value = value * base - d;
    }
    if (t[0] != '-') { fits = fits && value >= -FIX_MAX; value = -value; }
    if (!fits) read_error(in.line, "integer does not fit in 61 bits");
    return FIX(value);
}

/* [sign] digits [. digits] [e [sign] digits], or FALSE. Reserve FLONUM_WORDS before. */
static word parse_decimal(const unsigned char *t, size_t n)
{
    size_t i = 0, digits = 0;
    if (n == 6 && (!memcmp(t, "+nan.0", 6) || !memcmp(t, "-nan.0", 6))) return flonum(NAN);
    if (n == 6 && !memcmp(t, "+inf.0", 6)) return flonum(INFINITY);
    if (n == 6 && !memcmp(t, "-inf.0", 6)) return flonum(-INFINITY);
    if (i < n && (t[i] == '-' || t[i] == '+')) i++;
    while (i < n && is_digit(t[i])) i++, digits++;
    if (i < n && t[i] == '.') i++;
    while (i < n && is_digit(t[i])) i++, digits++;
    if (!digits) return FALSE;
    if (i < n && (t[i] == 'e' || t[i] == 'E')) {
        i++;
        if (i < n && (t[i] == '-' || t[i] == '+')) i++;
        if (i == n) return FALSE;
        while (i < n && is_digit(t[i])) i++;
    }
    /* strtod is correctly rounded, and stops at the delimiter. */
    return i == n ? flonum(strtod((const char *)t, NULL)) : FALSE;
}

/* The code point of the UTF-8 sequence that is exactly t[0..n), or -1. */
static long decode_utf8(const unsigned char *t, size_t n)
{
    static const long smallest[] = { 0, 0, 0x80, 0x800, 0x10000 };
    size_t size = t[0] < 0x80 ? 1 : t[0] < 0xC0 ? 0 : t[0] < 0xE0 ? 2 : t[0] < 0xF0 ? 3 : 4;
    long c = size == 1 ? t[0] : t[0] & (0x7F >> size);
    if (size != n) return -1;
    for (size_t i = 1; i < n; i++) {
        if ((t[i] & 0xC0) != 0x80) return -1;
        c = c << 6 | (t[i] & 0x3F);
    }
    return c >= smallest[n] && c <= CHAR_MAX_CODE ? c : -1;
}

/* What follows #\ : one character, xHH, or a name. */
static word parse_char(const unsigned char *t, size_t n)
{
    static const struct { const char *name; int code; } names[] = {
        { "space", ' ' }, { "newline", '\n' }, { "tab", '\t' }, { "return", '\r' }, { "nul", 0 },
    };
    long c = decode_utf8(t, n);
    if (c >= 0) return MAKE_CHAR(c);
    if (t[0] == 'x') {
        c = 0;
        for (size_t i = 1; i < n && c >= 0 && c <= CHAR_MAX_CODE; i++)
            c = hex_digit(t[i]) < 0 ? -1 : c * 16 + hex_digit(t[i]);
        if (c >= 0 && c <= CHAR_MAX_CODE) return MAKE_CHAR(c);
    }
    for (size_t i = 0; i < sizeof names / sizeof *names; i++)
        if (n == strlen(names[i].name) && !memcmp(t, names[i].name, n))
            return MAKE_CHAR(names[i].code);
    read_error(in.line, "unknown character name");
}

/* in.p is just after the opening quote. */
static word read_string(void)
{
    static unsigned char *buffer;
    static size_t capacity;
    size_t n = 0;
    int start = in.line;
    for (;;) {
        if (AT_END) read_error(start, "unterminated string");
        int c = *in.p++;
        if (c == '"') break;
        if (c == '\n') in.line++;
        if (c == '\\') {
            if (AT_END) read_error(start, "unterminated string");
            switch (c = *in.p++) {
            case 'n':  c = '\n'; break;
            case 't':  c = '\t'; break;
            case 'r':  c = '\r'; break;
            case '0':  c = 0;    break;
            case '\\': case '"': break;
            case 'x':                         /* \xHH; is one byte */
                for (c = 0; hex_digit(*in.p) >= 0 && c <= 0xFF; in.p++) c = c * 16 + hex_digit(*in.p);
                if (*in.p != ';' || in.p[-1] == 'x' || c > 0xFF) read_error(in.line, "bad \\x escape in string");
                in.p++;
                break;
            default: read_error(in.line, "unknown escape in string");
            }
        }
        GROW(buffer, n, capacity);
        buffer[n++] = c;
    }
    reserve(STRING_WORDS(n));
    return make_string(buffer, n);
}

/* A number, character, boolean or symbol: whatever is not punctuation. */
static word read_atom(void)
{
    const unsigned char *t = in.p;
    int is_char = LOOKING_AT('#', '\\');
    if (is_char) in.p += in.end - in.p >= 3 ? 3 : 2;      /* the character may be a delimiter */
    while (!AT_END && !is_delimiter(*in.p)) in.p++;
    size_t n = in.p - t;

    reserve(SYMBOL_WORDS + STRING_WORDS(n) + FLONUM_WORDS);
    if (is_char) {
        if (n == 2) read_error(in.line, "end of file after #\\");
        if (t[2] == '\n') in.line++;
        return parse_char(t + 2, n - 2);
    }
    if (t[0] == '#') {
        word x = FALSE;
        if (n == 2 && t[1] == 't') return TRUE;
        if (n == 2 && t[1] == 'f') return FALSE;
        if (n > 2 && t[1] == 'x') x = parse_integer(t + 2, n - 2, 16);
        if (x == FALSE) read_error(in.line, "unknown # syntax");
        return x;
    }
    if (t[0] == '|') read_error(in.line, "|...| symbols are not supported");
    word x = parse_integer(t, n, 10);
    if (x == FALSE) x = parse_decimal(t, n);
    return x == FALSE ? intern(t, n) : x;
}

/*
** What surrounds the current datum is described on the stack, one frame of 4
** words per level of nesting:
**
**     [first pair] [last pair] [line and shape of the opening bracket] [kind]
**
** For the prefixes ' ` , ,@ the first word is the symbol, such as `quote`.
*/
enum { IN_LIST, IN_VECTOR, AFTER_DOT, AFTER_TAIL, IN_QUOTE, IN_COMMENT };

#define FRAME_FIRST    stack_top[-4]
#define FRAME_LAST     stack_top[-3]
#define FRAME_BRACKET  stack_top[-2]          /* 2 * line + 1 if square */
#define FRAME_KIND     stack_top[-1]

static void open_frame(int kind, word first, int square)
{
    push(first);
    push(NIL);
    push(FIX(2 * in.line + square));
    push(FIX(kind));
}

/* Prefixes are skipped here. */
static void open_quote(const char *name, int width)
{
    size_t n = strlen(name);
    in.p += width;
    reserve(SYMBOL_WORDS + STRING_WORDS(n));
    open_frame(IN_QUOTE, intern((const unsigned char *)name, n), 0);
}

static word list_to_vector(word list)
{
    long n = length(list);
    reserve_keeping(1 + n, &list);
    word v = object(KIND_VECTOR, n);
    for (long i = 0; i < n; i++, list = CDR(list)) VECTOR_REF(v, i) = CAR(list);
    return v;
}

/* Read one datum; EOFVAL at the end of the text. */
static word read_datum(void)
{
    size_t base = stack_top - stack;
    word x;
    int c;

next:                                         /* a datum, or a closing bracket, must follow */
    skip_blanks();
    if (stack_top == stack + base) in.form_line = in.line;
    if (AT_END) {
        if (stack_top == stack + base) return EOFVAL;
        read_error(UNFIX(FRAME_BRACKET) >> 1, "end of file inside the form that starts here");
    }
    switch (c = *in.p) {
    case '(': case '[':
        open_frame(IN_LIST, NIL, c == '[');
        in.p++;
        goto next;
    case ')': case ']':
        if (stack_top == stack + base) read_error(in.line, "unexpected closing bracket");
        switch (UNFIX(FRAME_KIND)) {
        case AFTER_DOT:                read_error(in.line, "nothing after .");
        case IN_QUOTE: case IN_COMMENT: read_error(in.line, "nothing after prefix");
        }
        if ((UNFIX(FRAME_BRACKET) & 1) != (c == ']')) read_error(in.line, "mismatched brackets");
        in.p++;
        x = FRAME_FIRST;
        c = UNFIX(FRAME_KIND);
        stack_top -= 4;
        if (c == IN_VECTOR) x = list_to_vector(x);
        goto done;
    case '\'': open_quote("quote", 1);      goto next;
    case '`':  open_quote("quasiquote", 1); goto next;
    case ',':
        if (LOOKING_AT(',', '@')) open_quote("unquote-splicing", 2);
        else                      open_quote("unquote", 1);
        goto next;
    case '"':
        in.p++;
        x = read_string();
        goto done;
    case '#':
        if (LOOKING_AT('#', '(')) { open_frame(IN_VECTOR, NIL, 0);  in.p += 2; goto next; }
        if (LOOKING_AT('#', ';')) { open_frame(IN_COMMENT, NIL, 0); in.p += 2; goto next; }
        break;
    case '.':
        if (in.end - in.p > 1 && !is_delimiter(in.p[1])) break;
        if (stack_top == stack + base || FRAME_KIND != FIX(IN_LIST) || FRAME_FIRST == NIL)
            read_error(in.line, "misplaced .");
        FRAME_KIND = FIX(AFTER_DOT);
        in.p++;
        goto next;
    }
    x = read_atom();

done:                                         /* x is complete: put it where it belongs */
    if (stack_top == stack + base) return x;
    reserve_keeping(2 * PAIR_WORDS, &x);
    switch (UNFIX(FRAME_KIND)) {
    case IN_QUOTE:
        x = cons(FRAME_FIRST, cons(x, NIL));
        stack_top -= 4;
        goto done;
    case IN_COMMENT:
        stack_top -= 4;
        goto next;
    case AFTER_DOT:
        CDR(FRAME_LAST) = x;
        FRAME_KIND = FIX(AFTER_TAIL);
        goto next;
    case AFTER_TAIL:
        read_error(in.line, "more than one datum after .");
    default:                                  /* IN_LIST, IN_VECTOR */
        x = cons(x, NIL);
        if (FRAME_FIRST == NIL) FRAME_FIRST = x;
        else                    CDR(FRAME_LAST) = x;
        FRAME_LAST = x;
        goto next;
    }
}


/* ======================================================================== */
/* 5. Instructions                                                          */
/* ======================================================================== */

/*
** Bytecode is an array of 32-bit integers: an instruction followed by its
** operands. The machine has an accumulator, `acc`, and the stack. Each call has
** a frame, and `fp` points to its first argument:
**
**            [return address] [caller's fp] [procedure] [arg 0] [arg 1] ... [local]...
**                                                       ^ fp                         ^ sp
**
** Everything there is a tagged word, and only return addresses have tag `code`:
** that is how a backtrace finds the frames. Addresses in the code and in the
** stack are kept as indices, since both arrays move when they grow.
**
** Variables live in the frame. A closure copies the variables it captures, so
** a variable that is assigned lives in a *cell*, and it is the cell that is
** copied. A cell is never visible to the program.
*/
#define MACHINE_INSTRUCTIONS(I)                                               \
    I(HALT)             /*              end of run()                       */ \
    I(IMMEDIATE)        /* w            acc = w, sign extended             */ \
    I(CONSTANT)         /* k            acc = constants[k]                 */ \
    I(GLOBAL)           /* k            acc = value of symbol k            */ \
    I(SET_GLOBAL)       /* k                                               */ \
    I(DEFINE)           /* k                                               */ \
    I(LOCAL)            /* i            acc = fp[i]                        */ \
    I(LOCAL_CELL)       /* i            the same, through a cell; must     */ \
                        /*              follow LOCAL (see mark_assigned)   */ \
    I(FREE)             /* i            acc = captured variable i          */ \
    I(FREE_CELL)        /* i            the same, through a cell           */ \
    I(SET_LOCAL)        /* i            always through a cell              */ \
    I(SET_FREE)         /* i                                               */ \
    I(PUSH)             /*                                                 */ \
    I(PUSH_CELL)        /*              push a new cell containing acc     */ \
    I(PUSH_UNBOUND)     /* k            push an unbound cell, for symbol k */ \
    I(BOX)              /* i            put argument i in a cell           */ \
    I(DROP)             /* n            pop n words, keep acc              */ \
    I(JUMP)             /* pc                                              */ \
    I(JUMP_IF_FALSE)    /* pc                                              */ \
    I(CLOSURE)          /* pc header... captured variables are listed at pc*/ \
    I(FRAME)            /*              leave room for a return address    */ \
    I(CALL)             /* n            the procedure is below its n args  */ \
    I(TAIL_CALL)        /* n                                               */ \
    I(RETURN)           /*                                                 */ \
    I(FOLD)             /* unit inverse these four implement variadic +, < */ \
    I(FOLD_NEXT)        /*              etc. on top of the binary ones     */ \
    I(CHAIN)            /*                                                 */ \
    I(CHAIN_NEXT)       /*                                                 */

/*
** Primitives are instructions too: the last argument is in acc, the others are
** on the stack, the result goes to acc. For each there is also a procedure
** that contains just that instruction, for use as a value.
**
** Kind FOLDS and CHAINS: binary, and variadic when used as a value.
** Kind SPREAD: any number of arguments, always called as a procedure.
** Kind CONTROL: replaces its frame, so must be called as a procedure.
*/
enum { INLINE, FOLDS, CHAINS, SPREAD, CONTROL };

#define PRIMITIVES(P)                                                         \
    P(ADD, "+", 2, FOLDS)                 P(SUB, "-", 2, FOLDS)               \
    P(MUL, "*", 2, FOLDS)                 P(DIV, "/", 2, FOLDS)               \
    P(AND, "bitwise-and", 2, FOLDS)       P(OR, "bitwise-or", 2, FOLDS)       \
    P(XOR, "bitwise-xor", 2, FOLDS)                                           \
    P(EQ, "=", 2, CHAINS)                 P(LT, "<", 2, CHAINS)               \
    P(GT, ">", 2, CHAINS)                 P(LE, "<=", 2, CHAINS)              \
    P(GE, ">=", 2, CHAINS)                                                    \
    P(VECTOR, "vector", 0, SPREAD)        P(RECORD, "%record", 1, SPREAD)     \
    P(APPLY, "apply", 2, CONTROL)         P(CALLCC, "call/cc", 1, CONTROL)    \
    P(EXIT_TO, "%exit-to", 2, CONTROL)    P(CALL_AT, "%call-at", 2, CONTROL)  \
    P(CONS, "cons", 2, INLINE)            P(CAR, "car", 1, INLINE)            \
    P(CDR, "cdr", 1, INLINE)              P(SET_CAR, "set-car!", 2, INLINE)   \
    P(SET_CDR, "set-cdr!", 2, INLINE)     P(IS_EQ, "eq?", 2, INLINE)          \
    P(IS_PAIR, "pair?", 1, INLINE)        P(IS_NULL, "null?", 1, INLINE)      \
    P(IS_FIXNUM, "fixnum?", 1, INLINE)    P(IS_FLONUM, "flonum?", 1, INLINE)  \
    P(IS_CHAR, "char?", 1, INLINE)        P(IS_SYMBOL, "symbol?", 1, INLINE)  \
    P(IS_SPECIAL, "%special?", 1, INLINE) P(SPECIAL, "%special", 1, INLINE)   \
    P(SPECIAL_NUMBER, "%special-number", 1, INLINE)                           \
    P(IS_STRING, "string?", 1, INLINE)    P(IS_VECTOR, "vector?", 1, INLINE)  \
    P(IS_PROCEDURE, "procedure?", 1, INLINE)                                  \
    P(IS_RECORD, "record?", 1, INLINE)                                        \
    P(IS_BIGNUM, "bignum?", 1, INLINE)    P(IS_RATIO, "ratio?", 1, INLINE)    \
    P(QUOTIENT, "quotient", 2, INLINE)    P(REMAINDER, "remainder", 2, INLINE) \
    P(SHL, "shift-left", 2, INLINE)       P(SHR, "shift-right", 2, INLINE)    \
    P(WRAP_ADD, "wrap+", 2, INLINE)       P(WRAP_SUB, "wrap-", 2, INLINE)     \
    P(WRAP_MUL, "wrap*", 2, INLINE)                                           \
    P(FIX_TO_FLO, "fixnum->flonum", 1, INLINE)                                \
    P(FLO_TO_FIX, "flonum->fixnum", 1, INLINE)                                \
    P(FLSQRT, "flsqrt", 1, INLINE)        P(FLFLOOR, "flfloor", 1, INLINE)    \
    P(FLONUM_HIGH, "flonum-high", 1, INLINE)                                  \
    P(FLONUM_LOW, "flonum-low", 1, INLINE)                                    \
    P(MAKE_FLONUM, "make-flonum", 2, INLINE)                                  \
    P(CHAR_TO_INT, "char->integer", 1, INLINE)                                \
    P(INT_TO_CHAR, "integer->char", 1, INLINE)                                \
    P(STRING_LENGTH, "string-length", 1, INLINE)                              \
    P(BYTE_REF, "byte-ref", 2, INLINE)    P(BYTE_SET, "byte-set!", 3, INLINE) \
    P(VECTOR_LENGTH, "vector-length", 1, INLINE)                              \
    P(VECTOR_REF, "vector-ref", 2, INLINE)                                    \
    P(VECTOR_SET, "vector-set!", 3, INLINE)                                   \
    P(SYMBOL_VALUE, "symbol-value", 1, INLINE)                                \
    P(SET_SYMBOL_VALUE, "set-symbol-value!", 2, INLINE)                       \
    P(SYMBOL_BOUND, "symbol-bound?", 1, INLINE)                               \
    P(SYMBOL_NAME, "symbol-name", 1, INLINE)                                  \
    P(SYMBOL_HASH, "symbol-hash", 1, INLINE)                                  \
    P(RECORD_IS, "%record?", 2, INLINE)   P(RECORD_REF, "%record-ref", 2, INLINE) \
    P(RECORD_WORD, "%record-word", 2, INLINE) P(IS_F64VECTOR, "f64vector?", 1, INLINE) \
    P(IS_COMPLEX, "%flcomplex?", 1, INLINE)                                   \
    P(RECORD_SET, "%record-set!", 3, INLINE)                                  \
    P(VOID, "void", 0, INLINE)            P(EOF, "eof-object", 0, INLINE)     \
    P(MAKE_VECTOR, "make-vector", 2, INLINE)                                  \
    P(CLOSURE_PARTS, "%closure-parts", 1, INLINE)                             \
    P(MAKE_STRING, "make-string", 2, INLINE)                                  \
    P(STRING_COPY, "string-copy!", 5, INLINE)                                 \
    P(SUBSTRING, "substring", 3, INLINE)                                      \
    P(APPEND_TWO, "%string-append", 2, INLINE)                                \
    P(STRING_EQUAL, "string=?", 2, INLINE)                                    \
    P(STRING_HASH, "string-hash", 1, INLINE)                                  \
    P(FIND_BYTE, "%find-byte", 4, INLINE)                                     \
    P(STRING_TO_SYMBOL, "string->symbol", 1, INLINE)                          \
    P(MAKE_SYMBOL, "make-symbol", 1, INLINE)                                  \
    P(READ, "%read", 4, INLINE)           P(WRITE, "%write", 4, INLINE)       \
    P(OPEN, "%open", 2, INLINE)           P(CLOSE, "%close", 1, INLINE)       \
    P(ERROR_TEXT, "%error-text", 1, INLINE)                                   \
    P(DYNAMIC, "%dynamic", 0, INLINE)     P(SET_DYNAMIC, "%set-dynamic!", 1, INLINE) \
    P(DYNAMIC_BINDING, "%dynamic-binding", 1, INLINE)                         \
    P(THREAD, "%thread", 0, INLINE)                                         \
    P(TERMINAL, "%terminal?", 1, INLINE)                                      \
    P(BLAME, "%blame!", 1, INLINE)        P(NOTE_CALLER, "%note-caller!", 1, INLINE) \
    P(EXIT, "%exit", 1, INLINE)           P(CLOCK, "%clock", 0, INLINE)       \
    P(COMMAND_LINE, "command-line", 0, INLINE)

#define AS_MACHINE_ENUM(op)                OP_##op,
#define AS_PRIMITIVE_ENUM(op, name, n, k)  OP_##op,
#define AS_ROW(op, name, n, k)             { name, n, k },

enum { MACHINE_INSTRUCTIONS(AS_MACHINE_ENUM) PRIMITIVES(AS_PRIMITIVE_ENUM) OP_COUNT };

#define FIRST_PRIMITIVE OP_ADD

static const struct { const char *name; int arity, kind; } primitives[] = { PRIMITIVES(AS_ROW) };

static int32_t *code;
static int code_count, code_capacity;

/* The body of a procedure is preceded by a header; its closures point there. */
enum {
    H_ARITY,                                  /* number of required arguments */
    H_REST,                                   /* what to do with the others: */
    H_DEPTH,                                  /* most stack words used above fp */
    H_NAME,                                   /* constant: a symbol or #f */
    H_WHERE,                                  /* where it was defined; or, for a */
                                              /* primitive, minus its instruction */
    H_START,                                  /* first instruction, relative to the header */
    HEADER_SIZE
};
enum { REST_NONE, REST_LIST, REST_ON_STACK };

#define PROCEDURE_HEADER(f)  (code + SHIFT_OUT(CLOSURE_CODE(f)))

/* H_WHERE packs a file and a line. */
#define LINE_BITS      20
#define WHERE(file, line)  ((file) << LINE_BITS | ((line) & ((1 << LINE_BITS) - 1)))
#define WHERE_FILE(w)  ((w) >> LINE_BITS)
#define WHERE_LINE(w)  ((w) & ((1 << LINE_BITS) - 1))

static void print_procedure(word f)
{
    const int32_t *h = PROCEDURE_HEADER(f);
    word name = constants[h[H_NAME]];
    fputs("#<procedure ", stderr);
    if (name == FALSE) fputs("(anonymous)", stderr); else print_bytes(SYMBOL_NAME(name));
    if (h[H_WHERE] >= 0)
        fprintf(stderr, " %s:%d", file_names[WHERE_FILE(h[H_WHERE])], WHERE_LINE(h[H_WHERE]));
    fputc('>', stderr);
}

/* ---- Constants ----------------------------------------------------------- */

/* The first constants are symbols that the C code needs: the core forms, then
** one per primitive. */
enum {
    K_QUOTE, K_IF, K_SET, K_LAMBDA, K_BEGIN, K_LET, K_LETREC,
    K_DEFINE, K_DEFINE_MACRO, K_INCLUDE, K_DEFINE_PRIMITIVE, K_DECLARE,
    CORE_COUNT,
    /* Aliases that no program can shadow, for forms made by the compiler itself. */
    K_PRIVATE_LAMBDA = CORE_COUNT, K_PRIVATE_LETREC,
    K_TRAP, K_OVERFLOW, K_UNBOUND, K_CALL, K_ARITY,
    K_PRIMITIVES
};

static int add_constant(word w)
{
    /* Code tends to repeat itself: a short search finds most duplicates. */
    for (int i = constant_count - 1; i >= 0 && i >= constant_count - 32; i--)
        if (constants[i] == w) return i;
    GROW(constants, constant_count, constant_capacity);
    constants[constant_count] = w;
    return constant_count++;
}


/* ======================================================================== */
/* 6. Compiler                                                              */
/* ======================================================================== */

/*
** One pass, from S-expression to bytecode, in which a macro use is expanded
** when it is met. Instead of recursive functions there is a list of tasks, on
** the stack: compiling a form emits some code and pushes the tasks that will
** compile its parts and emit the rest, the first one on top. Code comes out in
** execution order, so little needs to be remembered between tasks:
*/
static int depth, max_depth;                  /* words above fp at this point of the code */

/*
** `scope` is the list of visible variables, innermost first, across procedure
** boundaries. `fn` is the procedure being compiled. Both are vectors in the
** heap, since they refer to heap values.
**
** Captured variables are discovered on the way, and copied when the closure is
** made. That works because the instruction that makes the closure lists them
** *after* the body. If one belongs to an outer procedure still, it becomes, in
** turn, a captured variable of the procedure in between.
*/
#define VAR_NAME(v)      VECTOR_REF(v, 0)
#define VAR_OWNER(v)     VECTOR_REF(v, 1)     /* the procedure (fn) that binds it */
#define VAR_SLOT(v)      VECTOR_REF(v, 2)     /* index from fp */
#define VAR_ASSIGNED(v)  VECTOR_REF(v, 3)     /* boolean: lives in a cell */
#define VAR_PUSH(v)      VECTOR_REF(v, 4)     /* address of the PUSH that binds it; #f: parameter */
#define VAR_USES(v)      VECTOR_REF(v, 5)     /* addresses of the instructions that read it */
#define VAR_FIELDS       6
#define VAR_WORDS        (1 + VAR_FIELDS + PAIR_WORDS)      /* with its place in a list */

#define FN_PARENT(f)     VECTOR_REF(f, 0)     /* saved values of `fn`... */
#define FN_SCOPE(f)      VECTOR_REF(f, 1)     /* `scope`... */
#define FN_DEPTH(f)      VECTOR_REF(f, 2)     /* `depth`... */
#define FN_MAX_DEPTH(f)  VECTOR_REF(f, 3)     /* and `max_depth` */
#define FN_HEADER(f)     VECTOR_REF(f, 4)     /* address in the code */
#define FN_CAPTURED(f)   VECTOR_REF(f, 5)     /* list of variables, last one first */
#define FN_BOXED(f)      VECTOR_REF(f, 6)     /* list of the assigned parameters */
#define FN_FIELDS        7

/* ---- Emitting code -------------------------------------------------------- */

static void emit(int32_t x)
{
    GROW(code, code_count, code_capacity);
    code[code_count++] = x;
}

static void emit2(int op, int32_t operand) { emit(op); emit(operand); }

static void change_depth(int change)
{
    depth += change;
    if (depth > max_depth) max_depth = depth;
}

static void emit_push(void)
{
    emit(OP_PUSH);
    change_depth(1);
}

static void emit_constant(word w)
{
    int is_pointer = IS_PAIR(w) || HAS_TAG(w, TAG_OBJECT);
    if (!is_pointer && (word)(sword)(int32_t)w == w) emit2(OP_IMMEDIATE, (int32_t)w);
    else emit2(OP_CONSTANT, add_constant(w));
}

/* A jump whose target is not known yet: returns the address to give to land(). */
static int emit_jump(int op)
{
    emit2(op, 0);
    return code_count - 1;
}

static void land(int hole) { code[hole] = code_count; }

/* ---- Variables ------------------------------------------------------------ */

static word new_variable(word name, int slot)
{
    word v = object(KIND_VECTOR, VAR_FIELDS);
    VAR_NAME(v) = name;
    VAR_OWNER(v) = fn;
    VAR_SLOT(v) = FIX(slot);
    VAR_ASSIGNED(v) = VAR_PUSH(v) = FALSE;
    VAR_USES(v) = NIL;
    return v;
}

/* The local variable of that name, or FALSE. */
static word lookup(word name)
{
    for (word s = scope; s != NIL; s = CDR(s))
        if (VAR_NAME(CAR(s)) == name) return CAR(s);
    return FALSE;
}

/* Position of v among the captured variables of fn; it is added if needed. */
static int captured_index(word v)
{
    word list = FN_CAPTURED(fn);
    while (list != NIL && CAR(list) != v) list = CDR(list);
    if (list == NIL) list = FN_CAPTURED(fn) = cons(v, FN_CAPTURED(fn));
    return length(CDR(list));                 /* the list is in reverse order */
}

static void emit_variable(word name)
{
    word v = lookup(name);
    if (v == FALSE) { emit2(OP_GLOBAL, add_constant(name)); return; }
    int through_cell = VAR_ASSIGNED(v) != FALSE;
    VAR_USES(v) = cons(FIX(code_count), VAR_USES(v));
    if (VAR_OWNER(v) == fn) emit2(OP_LOCAL + through_cell, UNFIX(VAR_SLOT(v)));
    else                    emit2(OP_FREE + through_cell, captured_index(v));
}

/* We just met the first assignment to v. The code emitted so far assumed that
** there would be none: correct it, so that v lives in a cell from the start. */
static void mark_assigned(word v)
{
    if (VAR_ASSIGNED(v) != FALSE) return;
    VAR_ASSIGNED(v) = TRUE;
    for (word u = VAR_USES(v); u != NIL; u = CDR(u))
        code[UNFIX(CAR(u))]++;                /* LOCAL -> LOCAL_CELL, FREE -> FREE_CELL */
    if (VAR_PUSH(v) != FALSE) code[UNFIX(VAR_PUSH(v))] = OP_PUSH_CELL;
    else FN_BOXED(VAR_OWNER(v)) = cons(v, FN_BOXED(VAR_OWNER(v)));
}

static void emit_assignment(word name)
{
    word v = lookup(name);
    if (v == FALSE) { emit2(OP_SET_GLOBAL, add_constant(name)); return; }
    mark_assigned(v);
    if (VAR_OWNER(v) == fn) emit2(OP_SET_LOCAL, UNFIX(VAR_SLOT(v)));
    else                    emit2(OP_SET_FREE, captured_index(v));
}

/* Bind a name that is visible in its own definition: it starts unbound. */
static void declare(word name)
{
    word v = new_variable(name, depth);
    VAR_ASSIGNED(v) = TRUE;
    scope = cons(v, scope);
    emit2(OP_PUSH_UNBOUND, add_constant(name));
    change_depth(1);
}

/* ---- Syntax checks --------------------------------------------------------- */

#define FIRST(x)   CAR(x)
#define SECOND(x)  CAR(CDR(x))
#define THIRD(x)   CAR(CDR(CDR(x)))

/* ((name init) ...) */
static long check_bindings(word bindings, word form)
{
    long n = length(bindings);
    if (n < 0) syntax_error("bad bindings", form);
    for (word b = bindings; b != NIL; b = CDR(b)) {
        word name = length(CAR(b)) == 2 ? FIRST(CAR(b)) : FALSE;
        if (!IS_SYMBOL(name)) syntax_error("bad binding, expected (name value)", CAR(b));
    }
    return n;
}

/* Is name among the first n elements of list? */
static int among_first(word name, word list, long n)
{
    for (; n > 0; n--, list = CDR(list)) if (CAR(list) == name) return 1;
    return 0;
}

/* (a b), (a . b) or b: returns the number of variables. */
static long check_parameters(word params, word form)
{
    long n = 0;
    for (word p = params; p != NIL; p = IS_PAIR(p) ? CDR(p) : NIL, n++) {
        word name = IS_PAIR(p) ? CAR(p) : p;
        if (!IS_SYMBOL(name)) syntax_error("bad parameter list", form);
        if (among_first(name, params, n)) syntax_error("duplicate parameter", form);
    }
    return n;
}

/* Turn a definition into a binding (name init). */
static word definition_to_binding(word form)
{
    word target = length(form) >= 2 ? SECOND(form) : FALSE;
    if (IS_PAIR(target) && IS_SYMBOL(CAR(target)))      /* (define (name . params) body...) */
        return cons(CAR(target), cons(cons(constants[K_PRIVATE_LAMBDA],
                                           cons(CDR(target), CDR(CDR(form)))), NIL));
    if (!IS_SYMBOL(target) || length(form) != 3) syntax_error("bad definition", form);
    return CDR(form);
}

/* ---- Macros and primitives ------------------------------------------------- */

static word run(word f, word args);

/* The macro procedure for this head of a form, or FALSE. */
static word macro_of(word head)
{
    if (!IS_SYMBOL(head) || lookup(head) != FALSE) return FALSE;
    for (word m = macros; m != NIL; m = CDR(m))
        if (CAR(CAR(m)) == head) return CDR(CAR(m));
    return FALSE;
}

/* K_IF for the symbol `if`, and so on; -1 if it is not a core form here. */
static int core_form(word head)
{
    if (!IS_SYMBOL(head)) return -1;
    if (head == constants[K_PRIVATE_LAMBDA]) return K_LAMBDA;
    if (head == constants[K_PRIVATE_LETREC]) return K_LETREC;
    for (int k = 0; k < CORE_COUNT; k++)
        if (constants[k] == head) return lookup(head) == FALSE ? k : -1;
    return -1;
}

/* The instruction that can replace a call to this global with n arguments, or
** 0. If the program has redefined the global, there is none. */
static int primitive_for(word head, long n)
{
    if (!IS_SYMBOL(head) || lookup(head) != FALSE) return 0;
    word f = SYMBOL_VALUE(head);
    if (!IS_CLOSURE(f)) return 0;
    const int32_t *h = PROCEDURE_HEADER(f);
    if (h[H_WHERE] >= 0 || constants[h[H_NAME]] != head) return 0;
    int op = -h[H_WHERE], i = op - FIRST_PRIMITIVE;
    switch (primitives[i].kind) {
    case INLINE: case CHAINS: return n == primitives[i].arity ? op : 0;
    case FOLDS:               return n >= 2 ? op : 0;
    default:                  return 0;
    }
}

/* ---- Tasks ------------------------------------------------------------------ */

enum {                    /* a                  b                 c              */
    T_EXPR,               /* form               name for lambda                  */
    T_BODY,               /* forms              definitions so far               */
    T_SEQUENCE,           /* forms                                               */
    T_THEN,               /* (then [else])                                       */
    T_ELSE,               /* ([else])           hole                             */
    T_JOIN,               /* hole                                                */
    T_LET,                /* bindings left      body              variables      */
    T_BIND,               /* variable                                            */
    T_LETREC,             /* bindings left      body                             */
    T_LEAVE_SCOPE,        /* outer scope        outer depth                      */
    T_SET,                /* name                                                */
    T_DEFINE,             /* name                                                */
    T_CALL,               /* expressions left   number done                      */
    T_PRIMITIVE,          /* expressions left   number done       instruction    */
    T_END_LAMBDA
};

#define TASK_WORDS 4
#define TASK_FORM  stack_top[-4]              /* `a` of the task on top */

/* `tail` is true if the value of this code is the value of the procedure. */
static void task(int kind, int tail, word a, word b, word c)
{
    push(a);
    push(b);
    push(c);
    push(FIX(2 * kind + tail));
}

/* A value was just computed in acc. */
static void finish(int tail)
{
    if (tail) emit(OP_RETURN);
}

/* Start a procedure; its body must then be compiled as a tail expression.
** `params` may be moved by this. */
static void begin_lambda(word params, word name, word form)
{
    long n = check_parameters(params, form);
    int slot = 0;
    push(name);
    reserve_keeping(1 + FN_FIELDS + n * VAR_WORDS, &params);
    name = pop();

    emit2(OP_CLOSURE, 0);
    word f = object(KIND_VECTOR, FN_FIELDS);
    FN_PARENT(f) = fn;
    FN_SCOPE(f) = scope;
    FN_DEPTH(f) = FIX(depth);
    FN_MAX_DEPTH(f) = FIX(max_depth);
    FN_HEADER(f) = FIX(code_count);
    FN_CAPTURED(f) = FN_BOXED(f) = NIL;
    fn = f;

    for (; IS_PAIR(params); params = CDR(params), slot++)
        scope = cons(new_variable(CAR(params), slot), scope);
    emit(slot);                                               /* H_ARITY */
    emit(params == NIL ? REST_NONE : REST_LIST);              /* H_REST  */
    if (params != NIL) scope = cons(new_variable(params, slot++), scope);
    emit(0);                                                  /* H_DEPTH, known at the end */
    emit(add_constant(name));                                 /* H_NAME  */
    emit(WHERE(in.file, in.form_line));                       /* H_WHERE */
    emit(HEADER_SIZE);                                        /* H_START */
    depth = max_depth = slot;
}

/* End it. Returns the address of its header. */
static int end_lambda(void)
{
    reserve(length(FN_CAPTURED(fn)) * PAIR_WORDS);
    int header = UNFIX(FN_HEADER(fn));
    word captured = FN_CAPTURED(fn), boxed = FN_BOXED(fn);

    code[header + H_DEPTH] = max_depth;
    if (boxed != NIL) {                       /* start with a detour that boxes parameters */
        code[header + H_START] = code_count - header;
        for (; boxed != NIL; boxed = CDR(boxed)) emit2(OP_BOX, UNFIX(VAR_SLOT(CAR(boxed))));
        emit2(OP_JUMP, header + HEADER_SIZE);
    }
    scope = FN_SCOPE(fn);
    depth = UNFIX(FN_DEPTH(fn));
    max_depth = UNFIX(FN_MAX_DEPTH(fn));
    fn = FN_PARENT(fn);

    /* The list of what to capture: slot i as i, captured variable i as ~i. */
    int n = length(captured);
    land(header - 1);
    emit(n);
    for (int i = 0; i < n; i++) emit(0);
    for (int i = 1; i <= n; i++, captured = CDR(captured)) {
        word v = CAR(captured);
        code[code_count - i] = VAR_OWNER(v) == fn ? UNFIX(VAR_SLOT(v)) : ~captured_index(v);
    }
    return header;
}

/* (let name ((x e) ...) body...)  =>  ((letrec ((name (lambda (x ...) body...))) name) e ...) */
static word expand_named_let(word form)
{
    if (length(form) < 4) syntax_error("bad let", form);
    long n = check_bindings(THIRD(form), form);
    reserve_keeping((2 * n + 10) * PAIR_WORDS, &form);
    word name = SECOND(form), names = NIL, inits = NIL;
    for (word b = THIRD(form); b != NIL; b = CDR(b)) {
        names = cons(FIRST(CAR(b)), names);
        inits = cons(SECOND(CAR(b)), inits);
    }
    word lambda = cons(constants[K_PRIVATE_LAMBDA], cons(reverse(names), CDR(CDR(CDR(form)))));
    word binding = cons(name, cons(lambda, NIL));
    word letrec = cons(constants[K_PRIVATE_LETREC], cons(cons(binding, NIL), cons(name, NIL)));
    return cons(letrec, reverse(inits));
}

/* Compile a form that is neither a variable nor a constant. */
static void compile_form(word x, word name, int tail)
{
    long n = length(x);
    if (n < 0) syntax_error("improper list in code", x);

    word macro = macro_of(CAR(x));
    if (macro != FALSE) {                     /* expand, then try again */
        task(T_EXPR, tail, FALSE, name, NIL);
        x = run(macro, CDR(x));
        TASK_FORM = x;
        return;
    }

    switch (core_form(CAR(x))) {
    case K_QUOTE:
        if (n != 2) syntax_error("bad quote", x);
        emit_constant(SECOND(x));
        finish(tail);
        return;
    case K_IF:
        if (n != 3 && n != 4) syntax_error("bad if", x);
        task(T_THEN, tail, CDR(CDR(x)), NIL, NIL);
        task(T_EXPR, 0, SECOND(x), FALSE, NIL);
        return;
    case K_SET:
        if (n != 3 || !IS_SYMBOL(SECOND(x))) syntax_error("bad set!", x);
        task(T_SET, tail, SECOND(x), NIL, NIL);
        task(T_EXPR, 0, THIRD(x), FALSE, NIL);
        return;
    case K_LAMBDA:
        if (n < 3) syntax_error("bad lambda", x);
        task(T_END_LAMBDA, tail, NIL, NIL, NIL);
        task(T_BODY, 1, CDR(CDR(x)), NIL, NIL);
        begin_lambda(SECOND(x), name, x);
        return;
    case K_BEGIN:
        task(T_SEQUENCE, tail, CDR(x), NIL, NIL);
        return;
    case K_LET:
        if (n >= 2 && IS_SYMBOL(SECOND(x))) {
            x = expand_named_let(x);
            task(T_EXPR, tail, x, FALSE, NIL);
            return;
        }
        if (n < 3) syntax_error("bad let", x);
        check_bindings(SECOND(x), x);
        task(T_LEAVE_SCOPE, tail, scope, FIX(depth), NIL);
        task(T_LET, tail, SECOND(x), CDR(CDR(x)), NIL);
        return;
    case K_LETREC:
        if (n < 3) syntax_error("bad letrec", x);
        n = check_bindings(SECOND(x), x);
        reserve_keeping(n * VAR_WORDS, &x);
        task(T_LEAVE_SCOPE, tail, scope, FIX(depth), NIL);
        task(T_LETREC, tail, SECOND(x), CDR(CDR(x)), NIL);
        for (word b = SECOND(x); b != NIL; b = CDR(b)) declare(FIRST(CAR(b)));
        return;
    case K_DEFINE:
        syntax_error("definition not at top level or at the start of a body", x);
    case K_DECLARE:                           /* (declare ...) is for the compiler: we have one thread and check everything */
        emit_constant(VOID);
        finish(tail);
        return;
    case K_DEFINE_MACRO: case K_INCLUDE: case K_DEFINE_PRIMITIVE:
        syntax_error("only allowed at top level", x);
    }

    int op = primitive_for(CAR(x), n - 1);
    if (op) {
        task(T_PRIMITIVE, tail, CDR(x), FIX(0), FIX(op));
        return;
    }
    if (!tail) {
        emit(OP_FRAME);
        change_depth(2);
    }
    task(T_CALL, tail, x, FIX(0), NIL);
}

/* Do the task on top of the stack. */
static void compile_step(void)
{
    reserve(8 * VAR_WORDS);                   /* enough for whatever is not reserved below */
    int kind = UNFIX(pop()), tail = kind & 1, done;
    word c = pop(), b = pop(), a = pop(), x;

    switch (kind >> 1) {
    case T_EXPR:
        if (IS_PAIR(a)) { compile_form(a, b, tail); return; }
        if (a == NIL) syntax_error("empty combination", a);
        if (IS_SYMBOL(a)) emit_variable(a); else emit_constant(a);
        finish(tail);
        return;

    case T_BODY:                              /* look for definitions, expanding macros */
        if (a == NIL) syntax_error("body without an expression", reverse(b));
        x = CAR(a);
        if (IS_PAIR(x) && macro_of(CAR(x)) != FALSE) {
            task(T_BODY, tail, a, b, NIL);
            x = run(macro_of(CAR(x)), CDR(x));
            push(x);
            reserve(PAIR_WORDS);
            x = pop();
            TASK_FORM = cons(x, CDR(TASK_FORM));    /* a copy: the source is not ours */
            return;
        }
        switch (IS_PAIR(x) ? core_form(CAR(x)) : -1) {
        case K_BEGIN: {                       /* splice */
            long n = length(x);
            if (n < 0) syntax_error("improper list in code", x);
            push(b);
            reserve_keeping(n * PAIR_WORDS, &a);
            b = pop();
            word forms = NIL, rest = CDR(a);
            for (x = CDR(CAR(a)); x != NIL; x = CDR(x)) forms = cons(CAR(x), forms);
            while (forms != NIL) {            /* reverse onto rest */
                word next = CDR(forms);
                CDR(forms) = rest;
                rest = forms;
                forms = next;
            }
            task(T_BODY, tail, rest, b, NIL);
            return;
        }
        case K_DECLARE:                       /* definitions may follow */
            if (CDR(a) == NIL) break;
            task(T_BODY, tail, CDR(a), b, NIL);
            return;
        case K_DEFINE:                        /* visible at once, computed later */
            x = definition_to_binding(x);
            declare(FIRST(x));
            task(T_BODY, tail, CDR(a), cons(x, b), NIL);
            return;
        }
        if (b == NIL) task(T_SEQUENCE, tail, a, NIL, NIL);
        else          task(T_LETREC, tail, reverse(b), a, NIL);
        return;

    case T_SEQUENCE:
        if (a == NIL) { emit_constant(VOID); finish(tail); return; }
        if (CDR(a) != NIL) task(T_SEQUENCE, tail, CDR(a), NIL, NIL);
        task(T_EXPR, tail && CDR(a) == NIL, CAR(a), FALSE, NIL);
        return;

    case T_THEN:
        task(T_ELSE, tail, CDR(a), FIX(emit_jump(OP_JUMP_IF_FALSE)), NIL);
        task(T_EXPR, tail, CAR(a), FALSE, NIL);
        return;
    case T_ELSE:
        if (!tail) task(T_JOIN, 0, FIX(emit_jump(OP_JUMP)), NIL, NIL);
        land(UNFIX(b));
        task(T_SEQUENCE, tail, a, NIL, NIL);
        return;
    case T_JOIN:
        land(UNFIX(a));
        return;

    case T_LET:                               /* the variables become visible together */
        if (a == NIL) {
            for (c = reverse(c); c != NIL; ) {
                x = CDR(c);
                CDR(c) = scope;
                scope = c;
                c = x;
            }
            task(T_BODY, tail, b, NIL, NIL);
            return;
        }
        x = new_variable(FIRST(CAR(a)), depth);
        task(T_LET, tail, CDR(a), b, cons(x, c));
        task(T_BIND, 0, x, NIL, NIL);
        task(T_EXPR, 0, SECOND(CAR(a)), FIRST(CAR(a)), NIL);
        return;
    case T_BIND:
        VAR_PUSH(a) = FIX(code_count);
        emit_push();
        return;
    case T_LETREC:                            /* the variables are declared already */
        if (a == NIL) { task(T_BODY, tail, b, NIL, NIL); return; }
        task(T_LETREC, tail, CDR(a), b, NIL);
        task(T_SET, 0, FIRST(CAR(a)), NIL, NIL);
        task(T_EXPR, 0, SECOND(CAR(a)), FIRST(CAR(a)), NIL);
        return;
    case T_LEAVE_SCOPE:
        if (!tail && depth > UNFIX(b)) emit2(OP_DROP, depth - UNFIX(b));
        depth = UNFIX(b);
        scope = a;
        return;

    case T_SET:
        emit_assignment(a);
        finish(tail);
        return;
    case T_DEFINE:
        emit2(OP_DEFINE, add_constant(a));
        finish(tail);
        return;

    case T_CALL:                              /* the operator is expression number 0 */
        done = UNFIX(b);
        if (done > 0) emit_push();
        if (a == NIL) {
            emit2(tail ? OP_TAIL_CALL : OP_CALL, done - 1);
            depth -= done + (tail ? 0 : 2);
            return;
        }
        task(T_CALL, tail, CDR(a), FIX(done + 1), NIL);
        task(T_EXPR, 0, CAR(a), FALSE, NIL);
        return;
    case T_PRIMITIVE: {                       /* (+ a b c) is (+ (+ a b) c) */
        done = UNFIX(b);
        int op = UNFIX(c), arity = primitives[op - FIRST_PRIMITIVE].arity;
        if (done >= arity) {                  /* the last argument is in acc */
            emit(op);
            if (arity > 0) depth -= arity - 1;
            if (a == NIL) { finish(tail); return; }
        }
        if (done > 0) emit_push();
        task(T_PRIMITIVE, tail, CDR(a), FIX(done + 1), c);
        task(T_EXPR, 0, CAR(a), FALSE, NIL);
        return;
    }

    case T_END_LAMBDA:
        end_lambda();
        finish(tail);
        return;
    }
}

/* Compile an expression to a procedure without parameters, which computes it
** and, if `define` is true, makes it the value of the global `name`. */
static word compile(word x, word name, int define)
{
    size_t base = stack_top - stack;
    int start = code_count + 2;               /* its header: after CLOSURE, which never runs */
    if (define) task(T_DEFINE, 1, name, NIL, NIL);
    task(T_EXPR, !define, x, name, NIL);
    begin_lambda(NIL, FALSE, NIL);
    while (stack_top > stack + base) compile_step();
    end_lambda();
    reserve(2);
    word f = object(KIND_CLOSURE, 1);
    CLOSURE_CODE(f) = SHIFT_IN(start, TAG_CODE);
    return f;
}


/* ======================================================================== */
/* 7. Virtual machine                                                       */
/* ======================================================================== */

/* The names of the procedures that were running, innermost first. */
static void backtrace(void)
{
    /* Return addresses are the only stack words with tag `code`. The procedure
    ** that was running is two words above. */
    int shown = 0;
    for (word *p = stack_top - 3; p >= stack && shown <= 20; p--)
        if (HAS_TAG(*p, TAG_CODE)) {
            fputs("\n  in ", stderr);
            if (++shown > 20) fputs("...", stderr); else print(p[2], 0);
        }
    fprintf(stderr, "\n  %s the top-level form at %s:%d\n",
            fn != FALSE ? "expanding macros in" : "in", FILE_NAME, in.form_line);
}

/* A primitive failed, and the program has not defined %trap (or not well). */
static _Noreturn void fatal(word op, word a, word b)
{
    const char *message = op == constants[K_OVERFLOW] ? "fixnum overflow"
                        : op == constants[K_UNBOUND]  ? "unbound variable"
                        : op == constants[K_CALL]     ? "not a procedure"
                        : op == constants[K_ARITY]    ? "wrong number of arguments"
                        : "bad argument";
    fprintf(stderr, "error: %s: (", message);
    print(op, 0); fputc(' ', stderr);
    print(a, 0);  fputc(' ', stderr);
    print(b, 0);  fputc(')', stderr);
    backtrace();
    exit(EXIT_ERROR);
}

#define BOTH_FIXNUMS(a, b)  IS_FIXNUM((a) | (b))

/* If both are numbers, get them as doubles. */
static int to_doubles(word a, word b, double *x, double *y)
{
    if (!(IS_FIXNUM(a) || IS_FLONUM(a)) || !(IS_FIXNUM(b) || IS_FLONUM(b))) return 0;
    *x = IS_FIXNUM(a) ? (double)UNFIX(a) : flonum_value(a);
    *y = IS_FIXNUM(b) ? (double)UNFIX(b) : flonum_value(b);
    return 1;
}

/* Is [start, start + count) within the string s? */
static int range_ok(word s, word start, word count)
{
    return IS_STRING(s) && IS_FIXNUM(start) && IS_FIXNUM(count)
        && UNFIX(start) >= 0 && UNFIX(count) >= 0
        && UNFIX(start) + UNFIX(count) <= (sword)STRING_LENGTH(s);
}

/* The result of a system call, or minus the error number. */
static word system_result(long result) { return FIX(result < 0 ? -errno : result); }

static word open_file(word path, word mode)
{
    int flags = mode == FIX(0) ? O_RDONLY : O_WRONLY | O_CREAT | O_TRUNC;
    size_t n = STRING_LENGTH(path);
    char *name = checked(malloc(n + 1));
    memcpy(name, STRING_BYTES(path), n);
    name[n] = 0;
    word fd = system_result(open_or_proc(name, flags, mode == FIX(2) ? 0777 : 0666, own_arguments));
    free(name);
    return fd;
}

/*
** Call f with a list of arguments, and return its result.
**
** This is used for each top-level form, and by the compiler to expand macros.
** It never nests more than that, so the C stack stays small.
*/
static word run(word f, word args)
{
    static sword run_count;
    sword id = ++run_count;
    size_t base = stack_top - stack;
    long n = 0;                               /* argument count, during calls */

    push(FIX(id));
    push(SHIFT_IN(0, TAG_CODE));              /* the return address is the HALT at 0 */
    push(FIX(0));
    push(f);
    for (; IS_PAIR(args); args = CDR(args), n++) push(CAR(args));

    /* The registers. The C compiler keeps them in machine registers, so they
    ** must be saved in memory wherever a GC may happen: see RESERVE. */
    const int32_t *pc = code;
    word *sp = stack_top, *fp = stack, acc = VOID;

    word a, b, trap_name;                     /* temporaries */
    double x, y;
    int op;

#define RESERVE(n)                                                           \
    do {                                                                     \
        if ((size_t)(heap_end - hp) < (size_t)(n) || gc_stress == 0) {       \
            *sp++ = acc; stack_top = sp; collect(n); acc = *--sp;            \
        }                                                                    \
    } while (0)

/* Call the global %trap, which stands for the primitive: if it returns, its
** value is the value of the operation. */
#define TRAP_AS(name, x, y)  do { trap_name = (name); a = (x); b = (y); goto trap; } while (0)
#define TRAP(x, y)           TRAP_AS(constants[K_PRIMITIVES + op - FIRST_PRIMITIVE], x, y)
#define CHECK(ok, x, y)      do { if (!(ok)) TRAP(x, y); } while (0)

#define RETURN_FLONUM(d) \
    do { double result = (d); acc = VOID; RESERVE(FLONUM_WORDS); acc = flonum(result); } while (0)

#define NEXT  break                           /* on to the next instruction */

    goto enter;

    for (;;) switch (op = *pc++) {

    /* ---- Variables and constants ---- */

    case OP_IMMEDIATE:  acc = (word)(sword)*pc++; NEXT;
    case OP_CONSTANT:   acc = constants[*pc++]; NEXT;
    case OP_GLOBAL:
        a = constants[*pc++];
    global_ref:
        acc = SYMBOL_VALUE(a);
        if (acc == UNBOUND) TRAP_AS(constants[K_UNBOUND], a, FALSE);
        NEXT;
    case OP_SET_GLOBAL:
        a = constants[*pc++];
        if (SYMBOL_VALUE(a) == UNBOUND) TRAP_AS(constants[K_UNBOUND], a, FALSE);
        SYMBOL_VALUE(a) = acc;
        acc = VOID;
        NEXT;
    case OP_DEFINE:     SYMBOL_VALUE(constants[*pc++]) = acc; acc = VOID; NEXT;
    case OP_LOCAL:      acc = fp[*pc++]; NEXT;
    case OP_FREE:       acc = CLOSURE_VAR(fp[-1], *pc++); NEXT;
    case OP_LOCAL_CELL: a = fp[*pc++]; goto cell_ref;
    case OP_FREE_CELL:  a = CLOSURE_VAR(fp[-1], *pc++); goto cell_ref;
    cell_ref:
        acc = CELL_VALUE(a);                  /* an unbound cell also knows its name */
        if (acc == UNBOUND) TRAP_AS(constants[K_UNBOUND], OBJECT_FIELD(a, 2), FALSE);
        NEXT;
    case OP_SET_LOCAL:  CELL_VALUE(fp[*pc++]) = acc; acc = VOID; NEXT;
    case OP_SET_FREE:   CELL_VALUE(CLOSURE_VAR(fp[-1], *pc++)) = acc; acc = VOID; NEXT;

    /* ---- Stack ---- */

    case OP_PUSH:       *sp++ = acc; NEXT;
    case OP_PUSH_CELL:  RESERVE(2); *sp++ = cell(acc); NEXT;
    case OP_BOX:        RESERVE(2); a = cell(fp[*pc]); fp[*pc++] = a; NEXT;
    case OP_PUSH_UNBOUND:
        RESERVE(3);
        a = object(KIND_CELL, 2);
        CELL_VALUE(a) = UNBOUND;
        OBJECT_FIELD(a, 2) = constants[*pc++];
        *sp++ = a;
        NEXT;
    case OP_DROP:       sp -= *pc++; NEXT;

    /* ---- Control ---- */

    case OP_JUMP:          pc = code + *pc; NEXT;
    case OP_JUMP_IF_FALSE: pc = acc == FALSE ? code + *pc : pc + 1; NEXT;
    case OP_CLOSURE: {
        const int32_t *captured = code + *pc++;
        int count = *captured++;
        RESERVE(2 + count);
        acc = object(KIND_CLOSURE, 1 + count);
        CLOSURE_CODE(acc) = SHIFT_IN(pc - code, TAG_CODE);
        for (int i = 0; i < count; i++, captured++)
            CLOSURE_VAR(acc, i) = *captured >= 0 ? fp[*captured] : CLOSURE_VAR(fp[-1], ~*captured);
        pc = captured;
        NEXT;
    }
    case OP_FRAME:                            /* filled by CALL; until then, not a frame */
        *sp++ = FIX(0);
        *sp++ = FIX(0);
        NEXT;
    case OP_CALL:
        n = *pc++;
        sp[-n - 3] = SHIFT_IN(pc - code, TAG_CODE);
        sp[-n - 2] = FIX(fp - stack);
        goto enter;
    case OP_TAIL_CALL:                        /* slide over the current frame */
        n = *pc++;
        for (long i = -1; i < n; i++) fp[i] = sp[i - n];
        sp = fp + n;
        goto enter;
    case OP_RETURN: do_return:
        sp = fp - 3;
    resume:
        pc = code + SHIFT_OUT(sp[0]);
        fp = stack + UNFIX(sp[1]);
        NEXT;
    case OP_HALT:
        /* A continuation may have brought us to the HALT of another run(). At top
        ** level that is harmless, but we cannot resume an expansion that is over. */
        if (sp != stack + base + 1 || (fn != FALSE && sp[-1] != FIX(id)))
            die("continuation called outside of the top-level form or macro expansion that made it");
        stack_top = stack + base;
        return acc;

    enter:                                    /* call: [procedure] [n arguments] are on the stack */
        a = sp[-n - 1];
        if (IS_CLOSURE(a)) {
            const int32_t *h = PROCEDURE_HEADER(a);
            if (n != h[H_ARITY] && (n < h[H_ARITY] || h[H_REST] == REST_NONE)) goto bad_arity;
            if (h[H_REST] == REST_LIST) {
                long extra = n - h[H_ARITY];
                RESERVE(extra * PAIR_WORDS);
                for (b = NIL; extra > 0; extra--, n--) b = cons(*--sp, b);
                *sp++ = b;
                n++;
            }
            if (stack_end - sp < h[H_DEPTH] + STACK_SLACK) {
                stack_top = sp;
                grow_stack(h[H_DEPTH]);
                sp = stack_top;
            }
            fp = sp - n;
            pc = h + h[H_START];
            NEXT;
        }
        if (IS_CONTINUATION(a)) {
            if (n != 1) goto bad_arity;
            acc = sp[-1];
            size_t count = COUNT_OF(a) - 1;
            stack_top = stack;                /* nothing there is needed any more */
            if ((size_t)(stack_end - stack) < count + STACK_SLACK) grow_stack(count);
            dynamic = OBJECT_FIELD(a, 1);
            memcpy(stack, &OBJECT_FIELD(a, 2), count * sizeof(word));
            sp = stack + count - 2;           /* its last words are a return address and a fp */
            goto resume;
        }
        trap_name = constants[K_CALL];
        goto trap_in_place;
    bad_arity:
        trap_name = constants[K_ARITY];
    trap_in_place:                            /* %trap is called instead of the procedure `a` */
        b = FIX(n);
        sp -= n + 1;
        if (a == SYMBOL_VALUE(constants[K_TRAP])) { stack_top = sp; fatal(trap_name, a, b); }
        goto call_trap;

    trap:                                     /* a primitive failed: call %trap from here */
        *sp++ = SHIFT_IN(pc - code, TAG_CODE);
        *sp++ = FIX(fp - stack);
    call_trap:
        if (!IS_CLOSURE(SYMBOL_VALUE(constants[K_TRAP]))) { stack_top = sp; fatal(trap_name, a, b); }
        *sp++ = SYMBOL_VALUE(constants[K_TRAP]);
        *sp++ = trap_name;
        *sp++ = a;
        *sp++ = b;
        n = 3;
        goto enter;

    case OP_APPLY: {                          /* fp[0]: procedure, arguments, sp[-1]: list of more */
        size_t given = sp - fp - 2;
        a = fp[0];
        b = sp[-1];
        n = length(b);
        CHECK(n >= 0, a, b);
        if (stack_end - sp < n + STACK_SLACK) {
            size_t frame = fp - stack;
            stack_top = sp;
            grow_stack(n);
            fp = stack + frame;
        }
        memmove(fp - 1, fp, (given + 1) * sizeof(word));
        for (sp = fp + given; b != NIL; b = CDR(b)) *sp++ = CAR(b);
        n += given;
        goto enter;
    }
    case OP_EXIT_TO:                          /* fp[1] is for R7RS; here an exit is like any continuation */
        sp--;                                 /* fall through */
    case OP_CALLCC: {                         /* fp[0]: procedure */
        size_t count = fp - 1 - stack;        /* up to our return address and saved fp */
        RESERVE(2 + count);
        a = object(KIND_CONTINUATION, 1 + count);
        OBJECT_FIELD(a, 1) = dynamic;
        memcpy(&OBJECT_FIELD(a, 2), stack, count * sizeof(word));
        fp[-1] = fp[0];
        fp[0] = a;
        n = 1;
        goto enter;
    }
    case OP_CALL_AT: {                        /* fp[0]: continuation, fp[1]: procedure to call there */
        a = fp[0], b = fp[1];
        CHECK(IS_CONTINUATION(a), a, b);
        size_t count = COUNT_OF(a) - 1;
        stack_top = stack;
        if ((size_t)(stack_end - stack) < count + STACK_SLACK) grow_stack(count);
        dynamic = OBJECT_FIELD(a, 1);
        memcpy(stack, &OBJECT_FIELD(a, 2), count * sizeof(word));
        sp = stack + count;
        *sp++ = b;
        n = 0;
        goto enter;
    }

    /*
    ** Variadic arithmetic as a value. The body of `+` is
    **
    **         FOLD 0 0;  again: ADD;  FOLD_NEXT again
    **
    ** and that of `<` is the same with CHAIN and LT. On top of the arguments
    ** there is one more word: how many of them were consumed.
    */
    case OP_FOLD: {                           /* operands: unit, whether (op x) is (op unit x) */
        word unit = FIX(pc[0]);
        int inverse = pc[1];
        pc += 2;
        n = sp - fp;
        if (n == 0) {
            acc = unit;
            a = fp[-1];
            if (inverse) goto bad_arity;
            goto do_return;
        }
        if (n == 1 && inverse && unit == FIX(0)) {           /* (- x) is not (- 0 x) if x is 0. */
            a = fp[0];
            *sp++ = FIX(1);                                  /* all consumed: if %trap returns, */
            pc += 1;                                         /* go on with FOLD_NEXT, which returns */
            if (a == FIX(FIX_MIN)) TRAP_AS(constants[K_OVERFLOW], a, FALSE);
            if (IS_FIXNUM(a)) acc = -a;
            else if (IS_FLONUM(a)) RETURN_FLONUM(-flonum_value(a));
            else TRAP_AS(constants[K_PRIMITIVES + OP_SUB - FIRST_PRIMITIVE], a, FALSE);
            goto do_return;
        }
        *sp++ = FIX(2);
        *sp++ = n == 1 && inverse ? unit : fp[0];
        acc = n > 1 ? fp[1] : inverse ? fp[0] : unit;
        NEXT;
    }
    case OP_FOLD_NEXT:
        n = UNFIX(sp[-1]);
        if (n >= sp - 1 - fp) goto do_return;
        sp[-1] = FIX(n + 1);
        *sp++ = acc;
        acc = fp[n];
        pc = code + *pc;
        NEXT;
    case OP_CHAIN:
        acc = TRUE;
        if (sp - fp < 2) goto do_return;
        *sp++ = FIX(2);
        *sp++ = fp[0];
        acc = fp[1];
        NEXT;
    case OP_CHAIN_NEXT:
        n = UNFIX(sp[-1]);
        if (acc == FALSE || n >= sp - 1 - fp) goto do_return;
        sp[-1] = FIX(n + 1);
        *sp++ = fp[n - 1];
        acc = fp[n];
        pc = code + *pc;
        NEXT;

    /* ---- Arithmetic ---- */

#define ARITHMETIC(OVERFLOWS, operator)                                      \
        a = *--sp;                                                           \
        b = acc;                                                             \
        if (BOTH_FIXNUMS(a, b)) {                                            \
            if (OVERFLOWS(a, b, &acc)) TRAP_AS(constants[K_OVERFLOW], a, b); \
            NEXT;                                                            \
        }                                                                    \
        CHECK(to_doubles(a, b, &x, &y), a, b);                               \
        RETURN_FLONUM(x operator y);                                         \
        NEXT

    case OP_ADD: ARITHMETIC(FIX_ADD_OVERFLOWS, +);
    case OP_SUB: ARITHMETIC(FIX_SUB_OVERFLOWS, -);
    case OP_MUL: ARITHMETIC(FIX_MUL_OVERFLOWS, *);
    case OP_DIV:                              /* exact if it can be */
        a = *--sp;
        b = acc;
        CHECK(to_doubles(a, b, &x, &y) && !(IS_FIXNUM(a) && b == FIX(0)), a, b);
        if (BOTH_FIXNUMS(a, b) && UNFIX(a) % UNFIX(b) == 0) goto quotient;
        RETURN_FLONUM(x / y);
        NEXT;
    case OP_QUOTIENT:
        a = *--sp;
        b = acc;
        CHECK(BOTH_FIXNUMS(a, b) && b != FIX(0), a, b);
    quotient:
        if (a == FIX(FIX_MIN) && b == FIX(-1)) TRAP_AS(constants[K_OVERFLOW], a, b);
        acc = FIX(UNFIX(a) / UNFIX(b));
        NEXT;

#define COMPARISON(operator)                                                 \
        a = *--sp;                                                           \
        b = acc;                                                             \
        if (BOTH_FIXNUMS(a, b)) { acc = BOOL((sword)a operator (sword)b); NEXT; } \
        CHECK(to_doubles(a, b, &x, &y), a, b);                               \
        acc = BOOL(x operator y);                                            \
        NEXT

    case OP_EQ: COMPARISON(==);
    case OP_LT: COMPARISON(<);
    case OP_GT: COMPARISON(>);
    case OP_LE: COMPARISON(<=);
    case OP_GE: COMPARISON(>=);

/*
** Most other primitives have one of three shapes: a check, then
**
**     UNARY     an expression of acc
**     BINARY    an expression of a and b
**     UPDATE    storing acc in a place that depends on a and b
*/
#define UNARY(ok, result) \
        CHECK(ok, acc, FALSE); acc = (result); NEXT
#define BINARY(ok, result) \
        a = *--sp; b = acc; CHECK(ok, a, b); acc = (result); NEXT
#define UPDATE(ok, place) \
        sp -= 2; a = sp[0]; b = sp[1]; CHECK(ok, a, b); place = acc; acc = VOID; NEXT

    /* These work on tagged words directly, the tag being 000. As an unsigned
    ** number, a negative one is huge: `<=` checks both bounds. */
    case OP_AND:       BINARY(BOTH_FIXNUMS(a, b), a & b);
    case OP_OR:        BINARY(BOTH_FIXNUMS(a, b), a | b);
    case OP_XOR:       BINARY(BOTH_FIXNUMS(a, b), a ^ b);
    case OP_WRAP_ADD:  BINARY(BOTH_FIXNUMS(a, b), a + b);
    case OP_WRAP_SUB:  BINARY(BOTH_FIXNUMS(a, b), a - b);
    case OP_WRAP_MUL:  BINARY(BOTH_FIXNUMS(a, b), (word)UNFIX(a) * b);
    case OP_REMAINDER: BINARY(BOTH_FIXNUMS(a, b) && b != FIX(0), FIX(UNFIX(a) % UNFIX(b)));
    case OP_SHL:       BINARY(BOTH_FIXNUMS(a, b) && b <= FIX(60), a << UNFIX(b));
    case OP_SHR:       BINARY(BOTH_FIXNUMS(a, b) && b <= FIX(60), FIX(UNFIX(a) >> UNFIX(b)));

    case OP_FIX_TO_FLO:                       /* always fits in a word: no need to reserve */
        UNARY(IS_FIXNUM(acc), flonum((double)UNFIX(acc)));
    case OP_FLO_TO_FIX:                       /* the bounds are exact, and exclude NaN */
        x = IS_FLONUM(acc) ? trunc(flonum_value(acc)) : NAN;
        UNARY(x >= (double)FIX_MIN && x < -(double)FIX_MIN, FIX((sword)x));
    case OP_FLSQRT:
        CHECK(IS_FLONUM(acc), acc, FALSE);
        RETURN_FLONUM(sqrt(flonum_value(acc)));
        NEXT;
    case OP_FLFLOOR:
        CHECK(IS_FLONUM(acc), acc, FALSE);
        RETURN_FLONUM(floor(flonum_value(acc)));
        NEXT;
    case OP_FLONUM_HIGH: UNARY(IS_FLONUM(acc), FIX(double_to_bits(flonum_value(acc)) >> 32));
    case OP_FLONUM_LOW:  UNARY(IS_FLONUM(acc), FIX(double_to_bits(flonum_value(acc)) & 0xFFFFFFFF));
    case OP_MAKE_FLONUM:
        a = *--sp;
        b = acc;
        CHECK(BOTH_FIXNUMS(a, b) && a <= FIX(0xFFFFFFFF) && b <= FIX(0xFFFFFFFF), a, b);
        RETURN_FLONUM(bits_to_double((word)UNFIX(a) << 32 | (word)UNFIX(b)));
        NEXT;

    /* ---- Types ---- */

    case OP_IS_EQ:        acc = BOOL(*--sp == acc); NEXT;
    case OP_IS_PAIR:      acc = BOOL(IS_PAIR(acc)); NEXT;
    case OP_IS_NULL:      acc = BOOL(acc == NIL); NEXT;
    case OP_IS_FIXNUM:    acc = BOOL(IS_FIXNUM(acc)); NEXT;
    case OP_IS_FLONUM:    acc = BOOL(IS_FLONUM(acc)); NEXT;
    case OP_IS_CHAR:      acc = BOOL(IS_CHAR(acc)); NEXT;
    case OP_IS_SPECIAL:   acc = BOOL(IS_SPECIAL(acc)); NEXT;
    case OP_SPECIAL:      acc = MAKE_SPECIAL(UNFIX(acc)); NEXT;
    case OP_SPECIAL_NUMBER: acc = FIX(SPECIAL_NUMBER(acc)); NEXT;
    case OP_IS_SYMBOL:    acc = BOOL(IS_SYMBOL(acc)); NEXT;
    case OP_IS_STRING:    acc = BOOL(IS_STRING(acc)); NEXT;
    case OP_IS_VECTOR:    acc = BOOL(IS_VECTOR(acc)); NEXT;
    case OP_IS_RECORD:    acc = BOOL(IS_RECORD(acc)); NEXT;
    case OP_IS_BIGNUM:    acc = BOOL(IS_BIGNUM(acc)); NEXT;
    case OP_IS_RATIO:     acc = BOOL(IS_RATIO(acc)); NEXT;
    case OP_IS_F64VECTOR: case OP_IS_COMPLEX: acc = FALSE; NEXT;    /* there are none here */
    case OP_IS_PROCEDURE: acc = BOOL(IS_CLOSURE(acc) || IS_CONTINUATION(acc)); NEXT;
    case OP_VOID:         acc = VOID; NEXT;
    case OP_EOF:          acc = EOFVAL; NEXT;

    /* ---- Pairs, vectors, records ---- */

    case OP_CONS:    RESERVE(PAIR_WORDS); acc = cons(sp[-1], acc); sp--; NEXT;
    case OP_CAR:     UNARY(IS_PAIR(acc), CAR(acc));
    case OP_CDR:     UNARY(IS_PAIR(acc), CDR(acc));
    case OP_SET_CAR: BINARY(IS_PAIR(a), (CAR(a) = b, VOID));
    case OP_SET_CDR: BINARY(IS_PAIR(a), (CDR(a) = b, VOID));

    case OP_VECTOR: case OP_RECORD:           /* the arguments are the fields */
        n = sp - fp;
        RESERVE(1 + n);
        acc = object(op == OP_VECTOR ? KIND_VECTOR : KIND_RECORD, n);
        memcpy(&OBJECT_FIELD(acc, 1), fp, n * sizeof(word));
        NEXT;
    case OP_CLOSURE_PARTS:                          /* we know nothing about it */
        RESERVE(2);
        acc = object(KIND_VECTOR, 1);
        VECTOR_REF(acc, 0) = FALSE;
        NEXT;
    case OP_MAKE_VECTOR:
        a = *--sp;
        CHECK(IS_FIXNUM(a) && a <= FIX(MAX_COUNT), a, acc);
        RESERVE(1 + UNFIX(a));
        b = object(KIND_VECTOR, UNFIX(a));
        for (long i = 0; i < UNFIX(a); i++) VECTOR_REF(b, i) = acc;
        acc = b;
        NEXT;
    case OP_VECTOR_LENGTH: UNARY(IS_VECTOR(acc), HEADER_COUNT_FIX(HEADER_OF(acc)));
    case OP_VECTOR_REF:    BINARY(IS_VECTOR(a) && INDEX_OK(a, b), VECTOR_REF(a, UNFIX(b)));
    case OP_VECTOR_SET:    UPDATE(IS_VECTOR(a) && INDEX_OK(a, b), VECTOR_REF(a, UNFIX(b)));
    case OP_RECORD_IS:     BINARY(1, BOOL(IS_RECORD(a) && RECORD_TYPE(a) == b));
    /* The language does not require these two checks. They are cheap here. */
    case OP_RECORD_WORD:                                    /* nor raw doubles in records */
    case OP_RECORD_REF:    BINARY(IS_RECORD(a) && INDEX_OK(a, b), RECORD_REF(a, UNFIX(b)));
    case OP_RECORD_SET:    UPDATE(IS_RECORD(a) && INDEX_OK(a, b), RECORD_REF(a, UNFIX(b)));

    /* ---- Characters, strings, symbols ---- */

    case OP_CHAR_TO_INT:   UNARY(IS_CHAR(acc), FIX(CHAR_CODE(acc)));
    case OP_INT_TO_CHAR:   UNARY(IS_FIXNUM(acc) && acc <= FIX(CHAR_MAX_CODE), MAKE_CHAR(UNFIX(acc)));
    case OP_STRING_LENGTH: UNARY(IS_STRING(acc), HEADER_COUNT_FIX(HEADER_OF(acc)));
    case OP_STRING_HASH:   UNARY(IS_STRING(acc), hash_bytes(STRING_BYTES(acc), STRING_LENGTH(acc)));
    case OP_STRING_EQUAL:  BINARY(IS_STRING(a) && IS_STRING(b), BOOL(strings_equal(a, b)));
    case OP_BYTE_REF:      BINARY(IS_STRING(a) && INDEX_OK(a, b), FIX(STRING_BYTES(a)[UNFIX(b)]));
    case OP_BYTE_SET:
        sp -= 2;
        a = sp[0];
        b = sp[1];
        CHECK(IS_STRING(a) && INDEX_OK(a, b) && IS_FIXNUM(acc) && acc <= FIX(255), a, b);
        STRING_BYTES(a)[UNFIX(b)] = UNFIX(acc);
        acc = VOID;
        NEXT;
    case OP_MAKE_STRING:
        a = *--sp;
        CHECK(IS_FIXNUM(a) && a <= FIX(MAX_COUNT) && IS_FIXNUM(acc) && acc <= FIX(255), a, acc);
        RESERVE(STRING_WORDS(UNFIX(a)));
        b = new_string(UNFIX(a));
        memset(STRING_BYTES(b), UNFIX(acc), UNFIX(a));
        acc = b;
        NEXT;
    case OP_STRING_COPY:                      /* to, start, from, start, count */
        sp -= 4;
        CHECK(range_ok(sp[0], sp[1], acc) && range_ok(sp[2], sp[3], acc), sp[0], sp[1]);
        memmove(STRING_BYTES(sp[0]) + UNFIX(sp[1]), STRING_BYTES(sp[2]) + UNFIX(sp[3]), UNFIX(acc));
        acc = VOID;
        NEXT;
    case OP_SUBSTRING:                        /* string, start, end */
        CHECK(IS_STRING(sp[-2]), sp[-2], FALSE);
        if (!(IS_FIXNUM(sp[-1]) && IS_FIXNUM(acc) && 0 <= UNFIX(sp[-1]) && UNFIX(sp[-1]) <= UNFIX(acc)
              && UNFIX(acc) <= (sword)STRING_LENGTH(sp[-2]))) {
            RESERVE(4);
            b = cons(sp[-1], cons(acc, NIL));             /* as rt_substring in runtime/c/system.c */
            CHECK(0, sp[-2], b);
        }
        RESERVE(STRING_WORDS(UNFIX(acc) - UNFIX(sp[-1])));
        b = new_string(UNFIX(acc) - UNFIX(sp[-1]));
        memcpy(STRING_BYTES(b), STRING_BYTES(sp[-2]) + UNFIX(sp[-1]), UNFIX(acc) - UNFIX(sp[-1]));
        sp -= 2;
        acc = b;
        NEXT;
    case OP_APPEND_TWO: {
        CHECK(IS_STRING(sp[-1]) && IS_STRING(acc), IS_STRING(sp[-1]) ? acc : sp[-1], FALSE);
        size_t first = STRING_LENGTH(sp[-1]), second = STRING_LENGTH(acc);
        RESERVE(STRING_WORDS(first + second));
        b = new_string(first + second);
        memcpy(STRING_BYTES(b), STRING_BYTES(sp[-1]), first);
        memcpy(STRING_BYTES(b) + first, STRING_BYTES(acc), second);
        sp -= 1;
        acc = b;
        NEXT;
    }
    case OP_FIND_BYTE: {                      /* string, byte, start, end */
        sp -= 3;
        CHECK(IS_STRING(sp[0]) && IS_FIXNUM(sp[1]) && IS_FIXNUM(sp[2]) && UNFIX(sp[2]) >= 0
              && IS_FIXNUM(acc) && UNFIX(acc) <= (sword)STRING_LENGTH(sp[0]), sp[0], sp[2]);
        const char *bytes = (const char *)STRING_BYTES(sp[0]), *found = NULL;
        if (UNFIX(sp[2]) < UNFIX(acc) && sp[1] <= FIX(255))
            found = memchr(bytes + UNFIX(sp[2]), (int)UNFIX(sp[1]), UNFIX(acc) - UNFIX(sp[2]));
        acc = found ? FIX(found - bytes) : FALSE;
        NEXT;
    }
    case OP_STRING_TO_SYMBOL: case OP_MAKE_SYMBOL:
        CHECK(IS_STRING(acc), acc, FALSE);
        RESERVE(SYMBOL_WORDS + STRING_WORDS(STRING_LENGTH(acc)));
        acc = (op == OP_MAKE_SYMBOL ? make_symbol : intern)(STRING_BYTES(acc), STRING_LENGTH(acc));
        NEXT;
    case OP_SYMBOL_NAME:      UNARY(IS_SYMBOL(acc), SYMBOL_NAME(acc));
    case OP_SYMBOL_HASH:      UNARY(IS_SYMBOL(acc), SYMBOL_HASH(acc));
    case OP_SYMBOL_BOUND:     UNARY(IS_SYMBOL(acc), BOOL(SYMBOL_VALUE(acc) != UNBOUND));
    case OP_SET_SYMBOL_VALUE: BINARY(IS_SYMBOL(a), (SYMBOL_VALUE(a) = b, VOID));
    case OP_SYMBOL_VALUE:
        CHECK(IS_SYMBOL(acc), acc, FALSE);
        a = acc;
        goto global_ref;

    /* ---- System ---- */

    case OP_DYNAMIC:      acc = dynamic; NEXT;
    case OP_THREAD:       acc = FALSE; NEXT;    /* there is only one */
    case OP_BLAME: case OP_NOTE_CALLER:  acc = VOID; NEXT;    /* for debuggers */
    case OP_SET_DYNAMIC:  dynamic = acc; acc = VOID; NEXT;
    case OP_DYNAMIC_BINDING:
        for (a = dynamic; IS_PAIR(a) && CAR(CAR(a)) != acc; a = CDR(a)) ;
        acc = IS_PAIR(a) ? CAR(a) : FALSE;
        NEXT;
    case OP_COMMAND_LINE: acc = arguments; NEXT;
    case OP_READ: case OP_WRITE: {            /* fd, string, start, count */
        sp -= 3;
        CHECK(IS_FIXNUM(sp[0]) && range_ok(sp[1], sp[2], acc), sp[0], sp[1]);
        unsigned char *bytes = STRING_BYTES(sp[1]) + UNFIX(sp[2]);
        acc = system_result(op == OP_READ ? read(UNFIX(sp[0]), bytes, UNFIX(acc))
                                          : write(UNFIX(sp[0]), bytes, UNFIX(acc)));
        NEXT;
    }
    case OP_OPEN:  BINARY(IS_STRING(a) && IS_FIXNUM(b) && b <= FIX(2), open_file(a, b));
    case OP_CLOSE: UNARY(IS_FIXNUM(acc), system_result(close(UNFIX(acc))));
    case OP_EXIT:
        CHECK(IS_FIXNUM(acc), acc, FALSE);
        exit(UNFIX(acc) & 0xFF);
    case OP_ERROR_TEXT: {
        CHECK(IS_FIXNUM(acc), acc, FALSE);
        const char *text = strerror(abs((int)UNFIX(acc)));
        RESERVE(SYMBOL_WORDS + STRING_WORDS(strlen(text)));
        acc = intern((const unsigned char *)text, strlen(text));
        NEXT;
    }
    case OP_TERMINAL: acc = IS_FIXNUM(acc) && isatty(UNFIX(acc)) ? TRUE : FALSE; NEXT;
    case OP_CLOCK: {
        struct timespec t;
        clock_gettime(CLOCK_MONOTONIC, &t);
        acc = FIX(t.tv_sec * 1000000000 + t.tv_nsec);
        NEXT;
    }

    default: die("internal error: bad instruction");
    }
}


/* ======================================================================== */
/* 8. Top level                                                             */
/* ======================================================================== */

static void load(const char *path);

/* (include "file"): the name is relative to the directory of the current file. */
static void include(word name)
{
    static int nesting;
    const char *current = file_names[in.file], *slash = strrchr(current, '/');
    size_t directory = slash && STRING_BYTES(name)[0] != '/' ? slash + 1 - current : 0;
    size_t n = STRING_LENGTH(name);
    char *path = checked(malloc(directory + n + 1));
    memcpy(path, current, directory);
    memcpy(path + directory, STRING_BYTES(name), n);
    path[directory + n] = 0;
    if (++nesting > 100) syntax_error("includes nested too deeply", name);
    load(path);
    nesting--;
    free(path);
}

/* Execute a top-level form. Those it expands to, if any, wait on the stack. */
static void top_level(word x)
{
    size_t base = stack_top - stack;
    push(x);
    while (stack_top > stack + base) {
        reserve(16 * PAIR_WORDS);
        x = pop();
        word head = IS_PAIR(x) ? CAR(x) : FALSE, target;
        long n = length(x);
        if (IS_PAIR(x) && n < 0) syntax_error("improper list in code", x);
        if (macro_of(head) != FALSE) {
            x = run(macro_of(head), CDR(x));
            push(x);
            continue;
        }
        switch (core_form(head)) {
        case K_BEGIN:                         /* the first form goes on top */
            for (long i = 1; i < n; i++) push(NIL);
            for (long i = 1; i < n; i++) { x = CDR(x); stack_top[-i] = CAR(x); }
            continue;
        case K_INCLUDE:
            target = n == 2 ? SECOND(x) : FALSE;
            if (!IS_STRING(target)) syntax_error("bad include", x);
            include(target);
            continue;
        case K_DEFINE_PRIMITIVE:              /* we know no words. Who calls it finds it unbound */
            continue;
        case K_DEFINE_MACRO:
            target = n >= 3 ? SECOND(x) : FALSE;
            if (!IS_PAIR(target) || !IS_SYMBOL(CAR(target))) syntax_error("bad define-macro", x);
            if (core_form(CAR(target)) >= 0) syntax_error("cannot redefine a core form", x);
            push(CAR(target));
            x = cons(constants[K_PRIVATE_LAMBDA], cons(CDR(target), CDR(CDR(x))));
            x = run(compile(x, CAR(target), 0), NIL);
            reserve_keeping(2 * PAIR_WORDS, &x);
            x = cons(pop(), x);
            macros = cons(x, macros);
            continue;
        case K_DEFINE:                        /* the last definition wins, also over a macro */
            x = definition_to_binding(x);
            target = FIRST(x);
            if (core_form(target) >= 0) syntax_error("cannot redefine a core form", target);
            if (macro_of(target) != FALSE) macros = cons(cons(target, FALSE), macros);
            run(compile(SECOND(x), target, 1), NIL);
            continue;
        }
        run(compile(x, FALSE, 0), NIL);
    }
}

/* Read and execute a file. */
static void load(const char *path)
{
    static int capacity;
    struct source outer = in;
    unsigned char *text = NULL;
    size_t size = 0, room = 0;

    FILE *f = fopen(path, "rb");
    if (!f) {
        if (file_count) fprintf(stderr, "%s:%d: ", FILE_NAME, in.form_line);
        fprintf(stderr, "cannot open %s: %s\n", path, strerror(errno));
        exit(EXIT_ERROR);
    }
    do {
        if (size + 1 >= room) text = checked(realloc(text, room = room ? 2 * room : 1 << 16));
        size += fread(text + size, 1, room - size - 1, f);
    } while (!feof(f) && !ferror(f));
    if (ferror(f)) { fprintf(stderr, "cannot read %s\n", path); exit(EXIT_ERROR); }
    fclose(f);
    text[size] = 0;                           /* the reader may look one byte ahead */

    GROW(file_names, file_count, capacity);
    file_names[file_count] = checked(strdup(path));
    in = (struct source){ text, text + size, file_count++, 1, 1 };
    for (word x; (x = read_datum()) != EOFVAL; ) top_level(x);
    free(text);
    in = outer;
}

static void append_constant(word w)
{
    GROW(constants, constant_count, constant_capacity);
    constants[constant_count++] = w;
}

/* The core symbols, and a procedure for each primitive. */
static void initialize(void)
{
    static const char *names[] = {            /* in the order of K_QUOTE... */
        "quote", "if", "set!", "lambda", "begin", "let", "letrec", "define", "define-macro",
        "include", "define-primitive", "declare", "lambda", "letrec", "%trap", "overflow", "unbound", "call", "arity",
    };
    const int primitive_count = sizeof primitives / sizeof *primitives;
    const char *stress = getenv("SEED_GC_STRESS");

    if (stress) gc_stress = atol(stress);
    grow_stack(1024);
    reserve(MIN_ROOM / 2);

    for (int i = 0; i < K_PRIMITIVES + primitive_count; i++) {
        const char *name = i < K_PRIMITIVES ? names[i] : primitives[i - K_PRIMITIVES].name;
        int private = i == K_PRIVATE_LAMBDA || i == K_PRIVATE_LETREC;
        append_constant((private ? make_symbol : intern)((const unsigned char *)name, strlen(name)));
    }

    emit(OP_HALT);                            /* at address 0: see run() */
    for (int i = 0; i < primitive_count; i++) {
        int op = FIRST_PRIMITIVE + i, arity = primitives[i].arity, kind = primitives[i].kind;
        int variadic = kind == FOLDS || kind == CHAINS;
        word f = object(KIND_CLOSURE, 1);
        CLOSURE_CODE(f) = SHIFT_IN(code_count, TAG_CODE);
        SYMBOL_VALUE(constants[K_PRIMITIVES + i]) = f;

        emit(variadic ? 0 : arity);                                          /* H_ARITY */
        emit(variadic || kind == SPREAD || op == OP_APPLY ? REST_ON_STACK : REST_NONE);        /* H_REST  */
        emit(arity + 4);                                                     /* H_DEPTH */
        emit(K_PRIMITIVES + i);                                              /* H_NAME  */
        emit(-op);                                                           /* H_WHERE */
        emit(HEADER_SIZE);                                                   /* H_START */
        if (variadic) {
            if (kind == FOLDS) {
                emit2(OP_FOLD, op == OP_MUL || op == OP_DIV ? 1 : op == OP_AND ? -1 : 0);
                emit(op == OP_SUB || op == OP_DIV);
            }
            else emit(OP_CHAIN);
            emit(op);
            emit2(kind == FOLDS ? OP_FOLD_NEXT : OP_CHAIN_NEXT, code_count - 1);
        }
        else {
            for (int k = 0; kind == INLINE && k < arity; k++) {
                emit2(OP_LOCAL, k);
                if (k < arity - 1) emit(OP_PUSH);
            }
            emit(op);
            emit(OP_RETURN);
        }
    }
}

int main(int argc, char **argv)
{
    own_arguments = argv;
    if (argc < 2) {
        fprintf(stderr, "usage: %s program.scm arg...\n", argv[0]);
        return 64;
    }
    initialize();
    for (int i = argc - 1; i >= 2; i--) {
        size_t n = strlen(argv[i]);
        reserve(STRING_WORDS(n) + PAIR_WORDS);
        arguments = cons(make_string(argv[i], n), arguments);
    }
    load(argv[1]);

    /* If the program defined `exit`, as the library does, it flushes the output. */
    reserve(SYMBOL_WORDS + STRING_WORDS(4) + PAIR_WORDS);
    word quit = SYMBOL_VALUE(intern((const unsigned char *)"exit", 4));
    if (IS_CLOSURE(quit)) run(quit, cons(FIX(0), NIL));
    return 0;
}
