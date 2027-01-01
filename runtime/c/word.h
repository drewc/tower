/*
** word.h - how values are laid out in memory
** ==========================================
**
** Every value is one 64-bit word. There are no C structs: all layout is
** decided here, by the macros below. (The prose version is docs/VALUES.md.)
**
** Heap objects start at addresses that are multiples of 8, so the low 3 bits
** of a pointer to one are always 000. We store a type tag in those free bits:
**
**      63                                            3 2   0
**     +-----------------------------------------------+-----+
**     |                   payload                     | tag |
**     +-----------------------------------------------+-----+
**
**     tag   meaning     payload
**     000   fixnum      signed 61-bit integer
**     001   pair        address of 2 words: [car][cdr]
**     010   object      address of a header word, followed by fields
**     011   flonum      \
**     110   flonum       > a double, rotated so that its exponent is the tag
**     111   flonum      /
**     100   code        a code address: closure entry or return address
**     101   constant    (), #f, #t, characters, object headers...
**
** This file only describes; it never allocates and has no state. It is shared
** by the seed interpreter and by the output of the C back end.
**
** Conventions: `w` is always a tagged word, `p` a raw address, `n` and `i` C
** integers. Macros evaluate their arguments once, except the type predicates
** marked (*), which must be given a variable, not an expression.
*/
#ifndef WORD_H
#define WORD_H

#include <stdint.h>
#include <string.h>

typedef uint64_t word;    /* any value, or raw bits      */
typedef int64_t  sword;   /* the same bits, read as signed */

_Static_assert(sizeof(void *) == 8, "word.h: a pointer must fit exactly in a word");
_Static_assert(sizeof(double) == 8, "word.h: doubles must be IEEE binary64");


/* ---- Tags ------------------------------------------------------------- */

#define TAG_BITS      3
#define TAG_MASK      ((word)7)                /* ...00111 */

#define TAG_FIXNUM    ((word)0)
#define TAG_PAIR      ((word)1)
#define TAG_OBJECT    ((word)2)
#define TAG_CODE      ((word)4)
#define TAG_CONSTANT  ((word)5)
                                               /* 3, 6 and 7: see Flonums */

#define TAG_OF(w)       ((word)(w) & TAG_MASK)      /* keep only the low 3 bits */

/* The same as TAG_OF(w) == (tag), but one instruction less for x86 where we branch on it,
** since 0 is the cheapest number to compare with. It subtracts in 32 bits so that gcc does
** not keep the difference as a second pointer to the object: loops would lack that register. */
#define HAS_TAG(w, tag) (TAG_OF((uint32_t)(w) - (uint32_t)(tag)) == 0)


/* ---- Shifted values: payload is a number, stored above the tag --------- */

/* Make room for the tag, then fill it in:   n  ->  nnn...n ttt */
#define SHIFT_IN(n, tag)  (((word)(n) << TAG_BITS) | (tag))

/* Drop the tag. Signed shift, so negative numbers stay negative. */
#define SHIFT_OUT(w)      ((sword)(w) >> TAG_BITS)


/* ---- Pointers: payload is an address, nothing is shifted --------------- */

/* The low bits of p are 000, so adding the tag just fills them in. */
#define TAG_PTR(p, tag)    ((word)(uintptr_t)(p) + (tag))

/* Subtract the tag (rather than masking) because we already know which one
** it is. The C compiler folds it into the load:  car = [reg - 1]. */
#define UNTAG_PTR(w, tag)  ((word *)(uintptr_t)((w) - (tag)))

/* Word number i of the object that w points to. Can be read or assigned. */
#ifndef __SANITIZE_THREAD__
#define FIELD(w, tag, i)   (UNTAG_PTR(w, tag)[i])
#else
/* Plain loads are enough to see an object that another thread has made: its
** address comes from the load, and processors respect that order. But the thread
** sanitizer does not know, so there each access to a field is atomic, and loads acquire. Only what fills a new object (INIT, CONS in vm.h)
** is not: so if an object gets to another thread by a store that does not release, or its content is read before, that is a
** race that the sanitizer reports (tests/smp). */
#define FIELD(w, tag, i)   (*(_Atomic word *)&UNTAG_PTR(w, tag)[i])
static inline word *seen(word *place) { (void)__atomic_load_n(place, __ATOMIC_ACQUIRE); return place; }
#endif


/* ---- Fixnums ----------------------------------------------------------- */

#define FIX(n)        SHIFT_IN(n, TAG_FIXNUM)  /* C integer -> value */
#define UNFIX(w)      SHIFT_OUT(w)             /* value -> C integer */
#define IS_FIXNUM(w)  HAS_TAG(w, TAG_FIXNUM)

#define FIX_MAX       (((sword)1 << 60) - 1)
#define FIX_MIN       (-FIX_MAX - 1)

/*
** The tag of fixnums is 000, so most arithmetic needs no untagging:
**
**     FIX(a) + FIX(b) == FIX(a + b)        FIX(a) < FIX(b)  iff  a < b
**
** and the 64-bit overflow flag is exactly the 61-bit overflow we must detect.
** Each of these stores its result in *r, and is true if it did not fit.
*/
#define FIX_ADD_OVERFLOWS(a, b, r)  __builtin_add_overflow((sword)(a), (sword)(b), (sword *)(r))
#define FIX_SUB_OVERFLOWS(a, b, r)  __builtin_sub_overflow((sword)(a), (sword)(b), (sword *)(r))
#define FIX_MUL_OVERFLOWS(a, b, r)  __builtin_mul_overflow(UNFIX(a), (sword)(b), (sword *)(r))

/* An address that is a multiple of 8 *is* a fixnum, counting in words. */
#define ADDRESS(p)      ((word)(uintptr_t)(p))
#define AT_ADDRESS(w)   ((word *)(uintptr_t)(w))


/* ---- Constants: tag 101 ------------------------------------------------ */

/*
** The low byte tells constants apart. Its top 5 bits count upwards:
**
**     0000 0101  0x05  #f              0101 0101  0x55  unbound
**     0001 0101  0x15  #t              0110 0101  0x65  moved
**     0010 0101  0x25  ()              1000 0101  0x85  character
**     0011 0101  0x35  void            0000 1101  0x0D  object header
**     0100 0101  0x45  eof                0111 0101  0x75  clauses
**                                         1001 0101  0x95  open end
**                                         1010 0101  0xA5  special
*/
#define FALSE    ((word)0x05)
#define TRUE     ((word)0x15)
#define NIL      ((word)0x25)
#define VOID     ((word)0x35)
#define EOFVAL   ((word)0x45)    /* not EOF: stdio.h has that name */
#define UNBOUND  ((word)0x55)    /* in a global with no value yet  */
#define MOVED    ((word)0x65)    /* GC only: "a forwarding address follows" */

#define CLAUSES  ((word)0x75)    /* only in closures: see CLOSURE_CODE */

/* GC only: a first word saying where a pair has moved, in the bits above the 0x65. */
#define MOVED_TO(p)       ((word)(uintptr_t)(p) << 8 | MOVED)
#define IS_MOVED(w)       (((w) & 0xFF) == MOVED)
#define MOVED_ADDRESS(w)  ((word *)(uintptr_t)((w) >> 8))

/*
** The cdr of a pair whose list is still being made (src/forwards.scm), with a number above it: vm.open_end is the current one of this
** processor. A capture of the stack that may lead to a second return, or to another processor, takes the next: so whoever
** finds the current one in his last pair knows that nobody else has a stack with this pair.
*/
#define OPEN_END(processor)  ((word)(processor) << 8 | 0x95)
#define NEXT_OPEN_END()      (vm.open_end += 1 << 16)

#define LOW_BYTE(w)  ((word)(w) & 0xFF)
#define BOOL(c)      ((c) ? TRUE : FALSE)      /* C condition -> value */

/* Characters: the code point sits above the low byte. */
#define CHAR_BYTE      ((word)0x85)
#define MAKE_CHAR(n)   (((word)(n) << 8) | CHAR_BYTE)
#define CHAR_CODE(w)   ((sword)((word)(w) >> 8))
#define IS_CHAR(w)     (LOW_BYTE(w) == CHAR_BYTE)
#define CHAR_MAX_CODE  0x10FFFF


/* Special objects, of which there is one for each number: #!optional and others of Gambit. Their names are in lib/output.scm. */
#define SPECIAL_BYTE       ((word)0xA5)
#define MAKE_SPECIAL(n)    (((word)(n) << 8) | SPECIAL_BYTE)
#define SPECIAL_NUMBER(w)  ((sword)((word)(w) >> 8))
#define IS_SPECIAL(w)      (LOW_BYTE(w) == SPECIAL_BYTE)


/* ---- Pairs:  [car][cdr], no header ------------------------------------- */

#define PAIR_WORDS   2
#define IS_PAIR(w)   HAS_TAG(w, TAG_PAIR)
#define CAR(w)       FIELD(w, TAG_PAIR, 0)
#define CDR(w)       FIELD(w, TAG_PAIR, 1)


/* ---- Objects:  [header][field 1][field 2]... --------------------------- */

/*
** The header says what kind of object this is, and how much follows:
**
**      63                          16 15       8 7        0
**     +------------------------------+----------+----------+
**     |            count             |   kind   |   0x0D   |
**     +------------------------------+----------+----------+
**
** `count` is a number of words, except for strings: a number of bytes.
** A header is itself a constant (tag 101), distinct from any value a program
** can hold, so the heap can be walked from object to object: a word that is a
** header starts an object, any other word starts a pair.
*/
#define HEADER_BYTE       ((word)0x0D)
#define HEADER(kind, n)   (((word)(n) << 16) | ((word)(kind) << 8) | HEADER_BYTE)

#define IS_HEADER(w)      (LOW_BYTE(w) == HEADER_BYTE)
#define HEADER_KIND(h)    (((word)(h) >> 8) & 0x1F)
#define HEADER_IS_RAW(h)  (((h) & 0xFF) == HEADER_BYTE && ((h) & KIND_RAW << 8))       /* a header, and its fields are raw bits? */
#define HEADER_COUNT(h)   ((word)(h) >> 16)

/*
** The same count as a tagged fixnum, in one shift: since kinds are < 32, the
** three bits that land in the tag are the zeros on top of the kind. (Not for closures: below.)
*/
#define HEADER_COUNT_FIX(h)  ((word)(h) >> 13)

/* Kinds. From KIND_RAW on, fields are raw bits: the GC must not look inside. */
#define KIND_CLOSURE       1    /* [code][free variable]...    */
#define KIND_VECTOR        2    /* [element]...                */
#define KIND_RECORD        3    /* [type descriptor][field]... */
#define KIND_SYMBOL        4    /* [value][name][hash]         */
#define KIND_CONTINUATION  5    /* [dynamic state][stack word] */
#define KIND_CELL          6    /* [value]                     */
#define KIND_RATIO         7    /* [numerator][denominator]    */
#define KIND_RAW          16
#define KIND_STRING       16    /* bytes, padded to a word     */
#define KIND_FLONUM       17    /* one raw double; in records: several */
#define KIND_BIGNUM       18    /* a large integer: digits...  */
#define KIND_NEGATIVE     19    /* ... of its absolute value   */
#define KIND_DOUBLES      20    /* f64vector: raw doubles      */
#define KIND_COMPLEX      21    /* [real part][imaginary part], raw doubles */

/* Field 0 is the header, so the fields proper are numbered from 1. */
#define OBJECT_FIELD(w, i)  FIELD(w, TAG_OBJECT, i)
#define HEADER_OF(w)        OBJECT_FIELD(w, 0)
#define KIND_OF(w)          HEADER_KIND(HEADER_OF(w))
#define COUNT_OF(w)         HEADER_COUNT(HEADER_OF(w))

/* (*) Checks the tag first: only objects have a header to look at. The kind
** is the second byte of the header: comparing that alone is one instruction. */
#define KIND_BYTE(w)        (((unsigned char *)UNTAG_PTR(w, TAG_OBJECT))[1])
#define HAS_KIND(w, kind)   (HAS_TAG(w, TAG_OBJECT) && KIND_BYTE(w) == (kind))

/* Number of whole words needed for n bytes. */
#define BYTES_TO_WORDS(n)   (((word)(n) + 7) >> 3)

/* Size in words of the object that header h introduces, header included. */
#define OBJECT_WORDS(h) \
    (1 + (HEADER_KIND(h) == KIND_STRING ? BYTES_TO_WORDS(HEADER_COUNT(h)) : HEADER_COUNT(h)))

/*
** Closures use the three bits on top of the kind: they say how many arguments the code takes, n + 1 for n from 0 to 6. So
** whoever calls an unknown procedure sees in one comparison that it is one, and that it takes these arguments; its code tests nothing. If the
** bits are 0, the code looks at the number of arguments itself: vm.argc.
** (Chez Scheme has a pointer tag for closures, and passes the number of arguments in a register.)
**
** The code is an address that is a multiple of 16, so it looks like a fixnum: to call it is a jump through memory.
**
** A procedure with several clauses has [code of the clause for n][CLAUSES][code for other numbers of arguments], and then its free variables.
*/
#define CLOSURE_TAKING(n)   ((word)KIND_CLOSURE | ((word)(n) + 1) << 5)
#define MAX_TAKEN           6
#define IS_CLOSURE(w)       (HAS_TAG(w, TAG_OBJECT) && (KIND_BYTE(w) & 0x1F) == KIND_CLOSURE)   /* (*) */
#define TAKES(w, n)         (HAS_TAG(w, TAG_OBJECT) && KIND_BYTE(w) == CLOSURE_TAKING(n))       /* (*) */
#define PROCEDURE_TAKES(w, n)  (KIND_BYTE(w) == CLOSURE_TAKING(n))       /* if it is known to be a closure */
#define CLOSURE_CODE(w)     OBJECT_FIELD(w, 1)
#define CLOSURE_VAR(w, i)   OBJECT_FIELD(w, 2 + (i))           /* i from 0 */

#define IS_VECTOR(w)        HAS_KIND(w, KIND_VECTOR)           /* (*) */
#define VECTOR_REF(w, i)    OBJECT_FIELD(w, 1 + (i))           /* i from 0 */

#define IS_RECORD(w)        HAS_KIND(w, KIND_RECORD)           /* (*) */
#define RECORD_TYPE(w)      OBJECT_FIELD(w, 1)
#define RECORD_REF(w, i)    OBJECT_FIELD(w, 1 + (i))           /* i = 0 is the type */

/*
** Fields that only ever hold flonums (src/places.scm finds them; docs/FLONUMS.md) come last, as raw doubles, in an object of kind 17 inside of the record:
**
**     [header][type][field]... [header: 17, n][double 1]...[double n]
**
** So whoever looks at the words one by one finds a header there, and skips them.
** (The collector divides objects of more than 8192 words into ranges, without looking. A record with raw
** doubles is smaller: src/places.scm makes sure of that.)
*/
#ifndef __SANITIZE_THREAD__
#define RECORD_DOUBLE(w, i)         bits_to_double(RECORD_REF(w, i))
#define SET_RECORD_DOUBLE(w, i, d)  (RECORD_REF(w, i) = double_to_bits(d))
#else                                                          /* one thread may write what another reads */
#define RECORD_DOUBLE(w, i)         bits_to_double(__atomic_load_n(&RECORD_REF(w, i), __ATOMIC_RELAXED))
#define SET_RECORD_DOUBLE(w, i, d)  __atomic_store_n(&RECORD_REF(w, i), double_to_bits(d), __ATOMIC_RELAXED)
#endif

/* Vectors of raw doubles: (srfi 160 f64). RECORD_DOUBLE counts from field 1, too. */
#define IS_DOUBLES(w)               HAS_KIND(w, KIND_DOUBLES)  /* (*) */

#define IS_SYMBOL(w)        HAS_KIND(w, KIND_SYMBOL)           /* (*) */
#define SYMBOL_FIELDS       3
#define SYMBOL_VALUE(w)     OBJECT_FIELD(w, 1)                 /* the global of that name */
#define SYMBOL_NAME(w)      OBJECT_FIELD(w, 2)                 /* a string */
#define SYMBOL_HASH(w)      OBJECT_FIELD(w, 3)                 /* a fixnum */

#define IS_CONTINUATION(w)  HAS_KIND(w, KIND_CONTINUATION)     /* (*) */
#define IS_CELL(w)          HAS_KIND(w, KIND_CELL)             /* (*) */
#define CELL_VALUE(w)       OBJECT_FIELD(w, 1)

/*
** Exact numbers that are not fixnums (docs/NUMBERS.md). The digits of a large
** integer are in base 2^60, the least significant one first, each stored as the
** fixnum it is. The last bit of the kind is the sign.
*/
#define DIGIT_BITS          60
#define DIGIT_MASK          FIX(FIX_MAX)
#define IS_RATIO(w)         HAS_KIND(w, KIND_RATIO)            /* (*) */
#define IS_BIGNUM(w)        (HAS_TAG(w, TAG_OBJECT) && (KIND_BYTE(w) & ~1) == KIND_BIGNUM)  /* (*) */

/* Strings are bytes: no terminator, and the padding is zeroed on allocation. */
#define IS_STRING(w)        HAS_KIND(w, KIND_STRING)           /* (*) */
#define STRING_BYTES(w)     ((unsigned char *)&OBJECT_FIELD(w, 1))
#define STRING_LENGTH(w)    COUNT_OF(w)


/* ---- Bounds checks ------------------------------------------------------ */

/*
** Is the tagged word i a valid index for the object w? One comparison answers
** three questions. As an unsigned number, a negative fixnum is huge. And with
** the count as a tagged fixnum, `i < count` compares all 64 bits, so the only
** thing left to check is the tag of i.
*/
#define INDEX_OK(w, i)  (IS_FIXNUM(i) && (word)(i) < HEADER_COUNT_FIX(HEADER_OF(w)))    /* (*) */


/* ---- Flonums: "float self-tagging" --------------------------------------- */

/*
** After Melancon, Serrano and Feeley, "Float Self-Tagging" (2025).
**
** A double is [sign 1][exponent 11][mantissa 52]. The top 3 bits of the
** exponent of nearly every double met in practice are 011 (magnitudes just
** below 2), 100 (2 and above) or 000 (zero). Rotating the word left by 4
** brings them (and the sign, just above) down to where tags live, and adding 3
** makes them 110, 111 and 011: three tags nobody else uses.
**
**      63  62    60 59                     0
**     +---+--------+------------------------+
**     | s |  eee   |      everything else   |      the bits of the double
**     +---+--------+------------------------+
**                                                  rotate by 4, + 3
**      63                       4   3  2   0
**     +--------------------------+---+-----+
**     |      everything else     | s | tag |       the tagged word
**     +--------------------------+---+-----+
**
** So 0.0 and magnitudes from 2^-255 to 2^257 cost no memory at all. The rest
** (infinities, NaN, the very large and some of the very small) is boxed: kind 17.
*/
#define FLONUM_BIAS    ((word)3)
#define FLONUM_ROTATE  4

/* Bit t is set if t is a flonum tag (3, 6 or 7), repeated so that the low 5
** bits of w can be used directly as a shift count: that is what `bt` does. */
#define FLONUM_TAGS    ((uint32_t)0xC8C8C8C8)
#define IS_FLONUM_WORD(w)  ((FLONUM_TAGS >> ((w) & 31)) & 1)
#define IS_FLONUM_BOX(w)   HAS_KIND(w, KIND_FLONUM)                   /* (*) */
#define IS_FLONUM(w)       (__builtin_expect(IS_FLONUM_WORD(w), 1) || IS_FLONUM_BOX(w))    /* (*) */
#define FLONUM_BOX_BITS(w) OBJECT_FIELD(w, 1)

#define FLONUM_WORDS   2        /* header, bits: the size of a box */

#define ROTATE_LEFT(x, n)   (((x) << (n)) | ((x) >> (64 - (n))))
#define ROTATE_RIGHT(x, n)  (((x) >> (n)) | ((x) << (64 - (n))))

/* Is v a pair or an object? The same trick. */
#define POINTER_TAGS   ((uint32_t)0x06060606)
#define IS_POINTER(v)  ((POINTER_TAGS >> ((v) & 31)) & 1)

/* Reinterpreting a double as bits is the one thing a macro cannot do well.
** memcpy is the portable way to say it; it compiles to a single `movq`. */
static inline word   double_to_bits(double d) { word b;   memcpy(&b, &d, 8); return b; }
static inline double bits_to_double(word b)   { double d; memcpy(&d, &b, 8); return d; }

/* If IS_FLONUM_WORD of the result is false, this double needs a box. */
static inline word flonum_encode(double d)
{
    word b = double_to_bits(d);
    return ROTATE_LEFT(b, FLONUM_ROTATE) + FLONUM_BIAS;
}

/* The double in a self-tagged word. */
static inline double flonum_decode(word w)
{
    word b = w - FLONUM_BIAS;
    return bits_to_double(ROTATE_RIGHT(b, FLONUM_ROTATE));
}

#ifdef CHECK_HEAP
_Noreturn void not_a_flonum(word w);    /* the compiler was wrong about a type */
# define CHECK_FLONUM(w)  (IS_FLONUM(w) ? (void)0 : not_a_flonum(w))
#else
# define CHECK_FLONUM(w)  ((void)0)
#endif

/* The double in any flonum. */
static inline double flonum_value(word w)
{
    CHECK_FLONUM(w);
    return __builtin_expect(IS_FLONUM_WORD(w), 1) ? flonum_decode(w) : bits_to_double(FLONUM_BOX_BITS(w));
}


/* ---- Complex numbers ---------------------------------------------------- */

/* Those whose parts are both flonums (docs/COMPLEX.md); the others are records of lib/r7rs/complex.scm. */
#define IS_COMPLEX(w)  HAS_KIND(w, KIND_COMPLEX)                      /* (*) */
static inline double complex_part(word w, int i)          /* 1: the real part, 2: the imaginary part */
{
#ifdef CHECK_HEAP
    if (!IS_COMPLEX(w)) not_a_flonum(w);
#endif
    return bits_to_double(OBJECT_FIELD(w, i));
}

#endif
