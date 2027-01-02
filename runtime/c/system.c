/*
** system.c - strings, symbols, input/output, start-up
** ===================================================
*/
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include "compat.h"
#include "runtime.h"
#include "explore.h"

_Noreturn void fatal(const char *message)
{
    fprintf(stderr, "fatal: %s\n", message);
#ifdef REPLAY
    replay_exit(70);                                        /* there may be other processes */
#endif
    exit(70);
}

#define FAIL(name, a, b)  TRAP(FALSE, intern(name, sizeof name - 1, &vm), a, b)

/* For TWO_DOUBLES in vm.h. */
#define IS_NUMBER(w)  (IS_FIXNUM(w) || IS_FLONUM(w))
int    rt_is_number(word w)            { return IS_NUMBER(w); }
int    rt_both_numbers(word a, word b) { return IS_NUMBER(a) && IS_NUMBER(b); }
struct doubles rt_to_doubles(word a, word b) { return (struct doubles){ number_value(a), number_value(b) }; }

/* a / b, or STOPPED if it is an error or the result needs a box. */
word rt_divide(word a, word b)
{
    if (!rt_both_numbers(a, b) || (IS_FIXNUM(a) && b == FIX(0)) || (a == FIX(FIX_MIN) && b == FIX(-1))) return STOPPED;
    if (IS_FIXNUM(a) && IS_FIXNUM(b) && (sword)a % (sword)b == 0) return FIX((sword)a / (sword)b);
    word w = flonum_encode(number_value(a) / number_value(b));
    return IS_FLONUM_WORD(w) ? w : STOPPED;
}


/* ---- Vectors and strings ------------------------------------------------------------ */

/* Space for an object of n words besides its header: at hp, or in blocks of its own. The tests are quiet (vm.h): these are primitives,
** which quiet code may use, and other code has tests of its own in every loop. */
#define ALLOCATE(object, name, args, header, n)                             \
    do {                                                                    \
        if ((n) + 1 < LARGE_WORDS) {                                        \
            QUIET_POLL_MORE(name, args, (n) + 1);                                  \
            object = TAG_PTR(hp, TAG_OBJECT);                               \
            hp += (n) + 1;                                                  \
        } else {                                                            \
            QUIET_POLL(name, args);                                         \
            if (UNLIKELY(!room_for(&vm, (n) + 1))) {                        \
                if (vm.denied) { vm.denied = 0; FAIL("memory", FIX((n) >> 17), FALSE); } \
                vm.denied = 1;                                              \
                QUIET_POLL(name, args);     /* fails, so we will be back */ \
            }                                                               \
            vm.denied = 0;                                                  \
            object = TAG_PTR(allocate_large(&vm, (n) + 1), TAG_OBJECT);       \
        }                                                                   \
        HEADER_OF(object) = (header);                                       \
    } while (0)

#define COUNT_OK(n)  (IS_FIXNUM(n) && (n) < FIX((word)1 << 32))

/* (make-vector n fill) */
SEGMENT(rt_make_vector)
{
    if (!COUNT_OK(a1)) FAIL("make-vector", a1, a2);
    size_t n = UNFIX(a1);
    word v;
    ALLOCATE(v, rt_make_vector, 2, HEADER(KIND_VECTOR, n), n);
    for (size_t i = 0; i < n; i++) VECTOR_REF(v, i) = a2;
    RETURN(v);
}

/* (make-f64vector n flonum) */
SEGMENT(rt_make_f64vector)
{
    if (!COUNT_OK(a1) || !IS_FLONUM(a2)) FAIL("make-f64vector", a1, a2);
    size_t n = UNFIX(a1);
    double d = flonum_value(a2);
    word v;
    ALLOCATE(v, rt_make_f64vector, 2, HEADER(KIND_DOUBLES, n), n);
    for (size_t i = 0; i < n; i++) OBJECT_FIELD(v, 1 + i) = double_to_bits(d);
    RETURN(v);
}

/* (%make-record type n): n fields besides the type, all #f */
SEGMENT(rt_make_record)
{
    if (!COUNT_OK(a2)) FAIL("%make-record", a1, a2);
    size_t n = UNFIX(a2) + 1;
    word r;
    ALLOCATE(r, rt_make_record, 2, HEADER(KIND_RECORD, n), n);
    OBJECT_FIELD(r, 1) = a1;
    for (size_t i = 2; i <= n; i++) OBJECT_FIELD(r, i) = FALSE;
    RETURN(r);
}

/* (make-string n byte) */
SEGMENT(rt_make_string)
{
    if (!COUNT_OK(a1) || !BYTE_OK(a2)) FAIL("make-string", a1, a2);
    size_t bytes = UNFIX(a1), n = BYTES_TO_WORDS(bytes);
    word s;
    ALLOCATE(s, rt_make_string, 2, HEADER(KIND_STRING, bytes), n);
    if (n) OBJECT_FIELD(s, n) = 0;                          /* the padding is always zero */
    memset(STRING_BYTES(s), (int)UNFIX(a2), bytes);
    RETURN(s);
}

/* (substring s start end) and (%string-append s t): programs do this so often that it is worth a procedure that
** checks once and writes each byte once. */
SEGMENT(rt_substring)
{
    if (!IS_STRING(a1)) FAIL("substring", a1, FALSE);
    if (!BOTH_FIXNUMS(a2, a3) || UNFIX(a2) < 0 || UNFIX(a2) > UNFIX(a3) || UNFIX(a3) > (sword)STRING_LENGTH(a1)) {
        POLL_MORE(rt_substring, 3, 4);
        word range = NIL;
        CONS(range, a3, range);
        CONS(range, a2, range);
        FAIL("substring", a1, range);
    }
    size_t bytes = UNFIX(a3) - UNFIX(a2), n = BYTES_TO_WORDS(bytes);
    word s;
    ALLOCATE(s, rt_substring, 3, HEADER(KIND_STRING, bytes), n);
    if (n) OBJECT_FIELD(s, n) = 0;
    memcpy(STRING_BYTES(s), STRING_BYTES(a1) + UNFIX(a2), bytes);
    RETURN(s);
}

SEGMENT(rt_string_append)
{
    if (!IS_STRING(a1) || !IS_STRING(a2)) FAIL("string-append", IS_STRING(a1) ? a2 : a1, FALSE);
    size_t first = STRING_LENGTH(a1), second = STRING_LENGTH(a2), bytes = first + second, n = BYTES_TO_WORDS(bytes);
    word s;
    ALLOCATE(s, rt_string_append, 2, HEADER(KIND_STRING, bytes), n);
    if (n) OBJECT_FIELD(s, n) = 0;
    memcpy(STRING_BYTES(s), STRING_BYTES(a1), first);
    memcpy(STRING_BYTES(s) + first, STRING_BYTES(a2), second);
    RETURN(s);
}


/* The same for the texts of R7RS, records with a string, and for no more than 1024 bytes: then the record and its
** string are allocated at once. lib/r7rs/strings.scm has checked everything. The arguments are the strings, not the texts:
** the characters of a text may be replaced by wider ones while we wait, in the test for space. */
#define SHORT_TEXT(name, args, type, bytes)                                 \
    size_t n = BYTES_TO_WORDS(bytes);                                       \
    POLL_MORE(name, args, n + 4);                                           \
    word s, r;                                                              \
    OBJECT(s, KIND_STRING, n);                                              \
    HEADER_OF(s) = HEADER(KIND_STRING, bytes);                              \
    if (n) OBJECT_FIELD(s, n) = 0;                                          \
    OBJECT(r, KIND_RECORD, 2);                                              \
    INIT(r, 0, type);                                                       \
    INIT(r, 1, s)

/* (%short-subtext string range type), the range from %short-range: 2048 * start + length */
SEGMENT(rt_short_subtext)
{
    size_t start = UNFIX(a2) >> 11, bytes = UNFIX(a2) & 2047;
    SHORT_TEXT(rt_short_subtext, 3, a3, bytes);
    memcpy(STRING_BYTES(s), STRING_BYTES(a1) + start, bytes);
    RETURN(r);
}

/* (%short-append string string type) */
SEGMENT(rt_short_append)
{
    size_t first = STRING_LENGTH(a1), second = STRING_LENGTH(a2), bytes = first + second;
    SHORT_TEXT(rt_short_append, 3, a3, bytes);
    memcpy(STRING_BYTES(s), STRING_BYTES(a1), first);
    memcpy(STRING_BYTES(s) + first, STRING_BYTES(a2), second);
    RETURN(r);
}

/* (%make-digits n): a large integer of n digits, all 0, to be filled in */
SEGMENT(rt_make_digits)
{
    if (!COUNT_OK(a1)) FAIL("%make-digits", a1, FALSE);
    size_t n = UNFIX(a1);
    word x;
    ALLOCATE(x, rt_make_digits, 1, HEADER(KIND_BIGNUM, n), n);
    memset(&OBJECT_FIELD(x, 1), 0, n * sizeof(word));
    RETURN(x);
}

/* (%new-digits n): the same, but there may be anything in it, as each digit will be written before it is read */
SEGMENT(rt_new_digits)
{
    if (!COUNT_OK(a1)) FAIL("%new-digits", a1, FALSE);
    size_t n = UNFIX(a1);
    word x;
    ALLOCATE(x, rt_new_digits, 1, HEADER(KIND_BIGNUM, n), n);
#ifdef CHECK_HEAP
    memset(&OBJECT_FIELD(x, 1), 0xA5, n * sizeof(word));
#endif
    RETURN(x);
}


/* ---- Symbols ----------------------------------------------------------------------------- */

/*
** The table of interned symbols: open addressing, never shrinks. Symbols made
** at run time live in malloc memory, like the static ones outside the heap:
** they never move and are never freed. Their value slots are roots.
*/
static word  *symbol_table;
static size_t symbol_slots, symbol_count;
static pthread_mutex_t symbol_lock = PTHREAD_MUTEX_INITIALIZER;

/* Where the symbol with this name is, or belongs. The hash is a fixnum. */
static word *find_symbol(const void *name, size_t n, word hash)
{
    return AT_ADDRESS(p_find_symbol(ADDRESS(symbol_table), symbol_slots - 1, ADDRESS(name), n, UNFIX(hash)));
}
static word hash_bytes(const void *bytes, size_t n) { return FIX(p_hash_bytes(ADDRESS(bytes), n)); }

static void insert_symbol(word s)
{
    word name = SYMBOL_NAME(s);
    if (2 * (symbol_count + 1) > symbol_slots) {
        word *old = symbol_table;
        size_t old_slots = symbol_slots;
        symbol_slots = symbol_slots ? 2 * symbol_slots : 1024;
        symbol_table = calloc(symbol_slots, sizeof(word));
        if (!symbol_table) fatal("out of memory");
        for (size_t i = 0; i < old_slots; i++)
            if (old[i])
                *find_symbol(STRING_BYTES(SYMBOL_NAME(old[i])), STRING_LENGTH(SYMBOL_NAME(old[i])),
                             SYMBOL_HASH(old[i])) = old[i];
        free(old);
    }
    word *slot = find_symbol(STRING_BYTES(name), STRING_LENGTH(name), SYMBOL_HASH(s));
    if (*slot == 0) { *slot = s; symbol_count++; }
}

static void lock_symbols(void)
{
    pthread_mutex_lock(&symbol_lock);
    if (symbol_count == 0)
        for (word *s = __start_tower_symbols; s < __stop_tower_symbols; s += 1 + SYMBOL_FIELDS) insert_symbol(TAG_PTR(s, TAG_OBJECT));
}

word intern_static(word symbol)
{
    word name = SYMBOL_NAME(symbol);
    lock_symbols();
    insert_symbol(symbol);
    word s = *find_symbol(STRING_BYTES(name), STRING_LENGTH(name), SYMBOL_HASH(symbol));
    pthread_mutex_unlock(&symbol_lock);
    return s;
}

word intern(const char *bytes, size_t n, struct processor *P)
{
    (void)P;
    word hash = hash_bytes(bytes, n);
    lock_symbols();
    word s = symbol_slots ? *find_symbol(bytes, n, hash) : 0;
    if (s == 0) {
        size_t name_words = 1 + BYTES_TO_WORDS(n);
        word *p = calloc(1 + SYMBOL_FIELDS + name_words, sizeof(word)), *name = p + 1 + SYMBOL_FIELDS;
        if (!p) fatal("out of memory");
        name[0] = HEADER(KIND_STRING, n);
        memcpy(name + 1, bytes, n);
        p[0] = HEADER(KIND_SYMBOL, SYMBOL_FIELDS);
        s = TAG_PTR(p, TAG_OBJECT);
        SYMBOL_VALUE(s) = UNBOUND;
        SYMBOL_NAME(s) = TAG_PTR(name, TAG_OBJECT);
        /* Of the copy: another thread can change the bytes meanwhile, if they are in the buffer of a port that both
        ** read from. Then there may be such a symbol after all, and that is the one. */
        SYMBOL_HASH(s) = hash = hash_bytes(STRING_BYTES(SYMBOL_NAME(s)), n);
        insert_symbol(s);
        add_root((word *)&SYMBOL_VALUE(s));
        s = *find_symbol(STRING_BYTES(SYMBOL_NAME(s)), n, hash);
    }
    pthread_mutex_unlock(&symbol_lock);
    return s;
}

/* (string->symbol s) */
SEGMENT(rt_string_gtsymbol)
{
    if (!IS_STRING(a1)) FAIL("string->symbol", a1, FALSE);
    RETURN(intern((char *)STRING_BYTES(a1), STRING_LENGTH(a1), &vm));
}

/* (%interned-symbol s): the symbol with this name if there is one, else #f; none is made. */
SEGMENT(rt_interned_symbol)
{
    if (!IS_STRING(a1)) FAIL("%interned-symbol", a1, FALSE);
    word hash = hash_bytes(STRING_BYTES(a1), STRING_LENGTH(a1));
    lock_symbols();
    word s = symbol_slots ? *find_symbol(STRING_BYTES(a1), STRING_LENGTH(a1), hash) : 0;
    pthread_mutex_unlock(&symbol_lock);
    RETURN(s ? s : FALSE);
}

/* (%substring->symbol s start end): for the reader. */
SEGMENT(rt_substring_gtsymbol)
{
    if (!IS_STRING(a1) || !BOTH_FIXNUMS(a2, a3) || UNFIX(a2) < 0 || UNFIX(a2) > UNFIX(a3) || UNFIX(a3) > (sword)STRING_LENGTH(a1))
        FAIL("%substring->symbol", a1, a2);
    RETURN(intern((char *)STRING_BYTES(a1) + UNFIX(a2), UNFIX(a3) - UNFIX(a2), &vm));
}

/* (make-symbol s): a new symbol, not in the table. */
SEGMENT(rt_make_symbol)
{
    if (!IS_STRING(a1)) FAIL("make-symbol", a1, FALSE);
    POLL(rt_make_symbol, 1);
    word s;
    OBJECT(s, KIND_SYMBOL, SYMBOL_FIELDS);
    SYMBOL_VALUE(s) = UNBOUND;
    SYMBOL_NAME(s) = a1;
    SYMBOL_HASH(s) = hash_bytes(STRING_BYTES(a1), STRING_LENGTH(a1));
    RETURN(s);
}


/* ---- Files ----------------------------------------------------------------------------------- */

/*
** System calls may block, and while we wait another processor may collect
** garbage and move the string. So this is like calling a host function that
** blocks, and the data goes through a buffer on the C stack.
*/
#define BUFFER_BYTES 65536
#define RANGE_OK(s, start, count) \
    (IS_STRING(s) && COUNT_OK(start) && COUNT_OK(count) && (start) + (count) <= FIX(STRING_LENGTH(s)))

static sword transfer(int writing, int fd, word string, size_t start, size_t count)
{
    struct host_call h;
    char buffer[BUFFER_BYTES];
    ssize_t n;
    if (count > BUFFER_BYTES) count = BUFFER_BYTES;
    if (writing) memcpy(buffer, STRING_BYTES(string) + start, count);
#ifdef REPLAY
    n = replay_transfer(writing, fd, buffer, count);
    if (!writing && n > 0) memcpy(STRING_BYTES(string) + start, buffer, n);
    return n;
#endif
    host_begin(&h, "transfer", &string, 1, HOST_BLOCKS);
    host_go(&h);
    do n = writing ? write(fd, buffer, count) : read(fd, buffer, count); while (n < 0 && errno == EINTR);
    if (n < 0) n = -errno;
    host_back(&h);
    host_end(&h, VOID);
    if (!writing && n > 0) memcpy(STRING_BYTES(string) + start, buffer, n);
    return n;
}

#define TRANSFER(writing)                                                   \
    do {                                                                    \
        SAVE_REGISTERS();                                                   \
        sword n_ = transfer(writing, (int)UNFIX(a1), a2, UNFIX(a3), UNFIX(a4)); \
        LOAD_REGISTERS();                                                   \
        RETURN(FIX(n_));                                                    \
    } while (0)

/* (%read fd string start count)   (%write fd string start count): how many bytes, or -errno */
SEGMENT(rt_read)
{
    word a4 = MORE(4);
    if (!IS_FIXNUM(a1) || !RANGE_OK(a2, a3, a4)) FAIL("%read", a1, a2);
    TRANSFER(0);
}
SEGMENT(rt_write)
{
    word a4 = MORE(4);
    if (!IS_FIXNUM(a1) || !RANGE_OK(a2, a3, a4)) FAIL("%write", a1, a2);
    TRANSFER(1);
}

/* The name of a file for the system: 0, or -errno if s cannot be one. */
int c_path(word s, char path[PATH_BYTES])
{
    if (!IS_STRING(s)) return -EINVAL;
    size_t n = STRING_LENGTH(s);
    if (n >= PATH_BYTES) return -ENAMETOOLONG;
    if (memchr(STRING_BYTES(s), 0, n)) return -EINVAL;
    memcpy(path, STRING_BYTES(s), n);
    path[n] = 0;
    return 0;
}

/* (%error-text n): what the system says about error number n or -n, a symbol */
SEGMENT(rt_error_text)
{
    if (!IS_FIXNUM(a1)) FAIL("%error-text", a1, FALSE);
    char buffer[256];
#ifdef __GLIBC__
    const char *text = strerror_r(abs((int)UNFIX(a1)), buffer, sizeof buffer);
#else                                                   /* POSIX's, which fills the buffer */
    const char *text = buffer;
    if (strerror_r(abs((int)UNFIX(a1)), buffer, sizeof buffer)) snprintf(buffer, sizeof buffer, "error %d", abs((int)UNFIX(a1)));
#endif
    RETURN(intern(text, strlen(text), &vm));
}

#ifndef __linux__
/* What Linux shows of this process in files, each string ended by a zero byte (lib/files.scm, lib/r7rs/system.scm), made when
** it is opened. */
static char **arguments;                                  /* of main, below */
static int open_file(const char *path, int flags, int mode)
{
    extern char **environ;
    char **strings = !strcmp(path, "/proc/self/cmdline") ? arguments : !strcmp(path, "/proc/self/environ") ? environ : NULL;
    if (!strings) return open(path, flags, mode);
    FILE *f = tmpfile();
    if (!f) return -1;
    for (; *strings; strings++) fwrite(*strings, 1, strlen(*strings) + 1, f);
    int fd = fflush(f) ? -1 : dup(fileno(f));
    fclose(f);
    if (fd >= 0) fcntl(fd, F_SETFD, FD_CLOEXEC), lseek(fd, 0, SEEK_SET);
    return fd;
}
#else
# define open_file open
#endif

/* (%open path mode): 0 read, 1 write, 2 write an executable, 3 write at the end of a file that only we may read */
SEGMENT(rt_open)
{
    static const int flags[] = { O_RDONLY, O_WRONLY | O_CREAT | O_TRUNC, O_WRONLY | O_CREAT | O_TRUNC,
                                 O_WRONLY | O_CREAT | O_APPEND };
    if (!IS_STRING(a1) || !IS_FIXNUM(a2) || a2 > FIX(3)) FAIL("%open", a1, a2);
    char path[PATH_BYTES];
    int error = c_path(a1, path);
    if (error) RETURN(FIX(error));
    int fd = REPLAYED('o', open_file(path, flags[UNFIX(a2)] | O_CLOEXEC, a2 == FIX(2) ? 0777 : a2 == FIX(3) ? 0600 : 0666));
    RETURN(FIX(fd < 0 ? -REPLAYED('e', errno) : fd));
}

/* (%close fd) */
SEGMENT(rt_close)
{
    if (!IS_FIXNUM(a1)) FAIL("%close", a1, FALSE);
    RETURN(FIX(poll_close((int)UNFIX(a1))));
}

/* (%exit code) */
SEGMENT(rt_exit)
{
    if (getenv("TOWER_STATS")) print_statistics();
#ifdef REPLAY
    int status = IS_FIXNUM(a1) ? (int)UNFIX(a1) : 70;
    if (!replay_exit_stops(status)) replay_exit(status);
    JUMP1(ENTRY_OF(replay_handler(), 1), replay_handler(), FIX(REPLAY_STOP));
#endif
    exit(IS_FIXNUM(a1) ? (int)UNFIX(a1) : 70);
}

/* (%terminal? fd): is a person watching? */
SEGMENT(rt_terminalP)
{
    RETURN(IS_FIXNUM(a1) && isatty((int)UNFIX(a1)) ? TRUE : FALSE);
}

/* (%edit-terminal fd on?): for a line editor, each byte is there at once, and none is shown; control-C is still a signal.
** Returns 65536 * its rows + its columns, or #f if fd is no terminal. Off, or when the program ends: as it was before.
** With a number instead of on?: keep this row, the last one, or give it back if it is 0. */
static struct termios usual_terminal;
static int edited_terminal = -1;

static void restore_terminal(void)
{
    if (edited_terminal >= 0) tcsetattr(edited_terminal, TCSADRAIN, &usual_terminal);
    edited_terminal = -1;
}

/* The last row of the terminal, if the REPL keeps it for its modeline: then only the rows above it scroll. When we leave, all do again. */
static int reserved_row;
static void free_row(void)
{
    char s[64];
    int n = snprintf(s, sizeof s, "\0337\033[r\033[%d;1H\033[K\0338", reserved_row);
    if (reserved_row && write(1, s, (size_t)n) < 0) return;
    reserved_row = 0;
}

SEGMENT(rt_edit_terminal)
{
    int fd = IS_FIXNUM(a1) ? (int)UNFIX(a1) : -1;
    if (a2 == FALSE) {
        restore_terminal();
        RETURN(FALSE);
    }
    if (IS_FIXNUM(a2)) {
        static int registered;
        if (a2 == FIX(0)) free_row();
        else {
            if (!registered++) atexit(free_row);
            reserved_row = (int)UNFIX(a2);
        }
        RETURN(FALSE);
    }
    if (edited_terminal < 0) {
        static int registered;
        if (tcgetattr(fd, &usual_terminal)) RETURN(FALSE);
        if (!registered++) atexit(restore_terminal);
        struct termios t = usual_terminal;
        t.c_lflag &= ~(tcflag_t)(ICANON | ECHO | IEXTEN);
        t.c_iflag &= ~(tcflag_t)(IXON | INLCR | ISTRIP);    /* Return stays 10: what is typed ahead may be for the program */
        t.c_cc[VMIN] = 1;
        t.c_cc[VTIME] = 0;
        if (tcsetattr(fd, TCSADRAIN, &t)) RETURN(FALSE);
        edited_terminal = fd;
    }
    struct winsize size;
    RETURN(ioctl(fd, TIOCGWINSZ, &size) ? FALSE : FIX(size.ws_row * 65536 + size.ws_col));
}

word clock_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (word)t.tv_sec * 1000000000 + t.tv_nsec;
}

/* (%clock): nanoseconds */
SEGMENT(rt_clock)
{
    STEP(rt_clock, 0, STEP_CLOCK, FALSE, 0, FALSE);
#ifdef EXPLORE
    if (EXPLORING) RETURN(explored_clock);
#endif
    RETURN(FIX(REPLAYED('c', clock_ns())));
}

/*
** To read the clock takes 20 ns on many machines, but 1500 where Linux does not trust the counter of the processor (clocksource hpet):
** more than all the rest of an operation with a time limit, most of which are never reached. The time of the last tick of the system can always be
** read in 5. So that is what we use as long as a few milliseconds do not matter.
*/
word about_now(void)                                        /* somewhat later than now, by less than 20 ms */
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC_COARSE, &t);
    return (word)t.tv_sec * 1000000000 + t.tv_nsec + 20000000;
}

#if defined(EXPLORE) || defined(REPLAY)                     /* there, the time is what somebody says */
# define ROUGHLY  0
#else
# define ROUGHLY  1
#endif

/* (%deadline ns): the time in so many nanoseconds; if this is a second or more, up to 20 ms later, never earlier. */
SEGMENT(rt_deadline)
{
    STEP(rt_deadline, 1, STEP_CLOCK, FALSE, 0, FALSE);
#ifdef EXPLORE
    if (EXPLORING) RETURN(explored_clock + a1);
#endif
    if (ROUGHLY && UNFIX(a1) >= 1000000000) RETURN(FIX(about_now()) + a1);
    RETURN(FIX(REPLAYED('c', clock_ns())) + a1);
}

/* (%passed? time): is it that time by now? */
SEGMENT(rt_passedP)
{
    STEP(rt_passedP, 1, STEP_CLOCK, FALSE, 0, FALSE);
#ifdef EXPLORE
    if (EXPLORING) RETURN(BOOL((sword)explored_clock >= (sword)a1));
#endif
    if (ROUGHLY && UNFIX(a1) > (sword)about_now()) RETURN(FALSE);        /* signed: a time before the clock began has passed */
    RETURN(BOOL((sword)REPLAYED('c', clock_ns()) >= UNFIX(a1)));
}

/* (%any-of n): one of 0 ... n - 1, for `select', which shall not always prefer the same. (Marsaglia, Xorshift RNGs, 2003.) */
SEGMENT(rt_any_of)
{
    vm.random ^= vm.random << 13, vm.random ^= vm.random >> 7, vm.random ^= vm.random << 17;
    RETURN(FIX((vm.random >> 32) % (word)UNFIX(a1)));
}

_Thread_local struct processor vm;

static int arguments_count;
static char **arguments;

/* (command-line) */
SEGMENT(rt_command_line)
{
    size_t words = 0;
    for (int i = 1; i < arguments_count; i++) words += 8 + BYTES_TO_WORDS(strlen(arguments[i]));
    POLL_MORE(rt_command_line, 0, words);
    word l = NIL;
    for (int i = arguments_count - 1; i > 0; i--) {
        size_t bytes = strlen(arguments[i]), n = BYTES_TO_WORDS(bytes);
        word s;
        OBJECT(s, KIND_STRING, n);
        HEADER_OF(s) = HEADER(KIND_STRING, bytes);
        if (n) OBJECT_FIELD(s, n) = 0;
        memcpy(STRING_BYTES(s), arguments[i], bytes);
        CONS(l, s, l);
    }
    RETURN(l);
}



/* ---- Start-up ------------------------------------------------------------------------------------ */

int main(int argc, char **argv)
{
    arguments_count = argc;
    arguments = argv;
#ifndef __linux__
    static char self[PATH_BYTES];
    if (!own_executable(self, sizeof self)) setenv("TOWER_SELF", self, 1);     /* for the shells that we start: src/run.scm */
#endif
    heap_init();
    struct processor *P = &vm;
    P->dynamic = NIL;
    P->thread = FALSE;
    start_processor(P);
    word *sp = P->sp, *hp = P->hp;
    for (struct binding *b = __start_tower_bindings; b < __stop_tower_bindings; b++) SYMBOL_VALUE(b->symbol) = b->value;
    FRAME(0, rt_end);
    tower_run(f__main, sp, hp, FALSE, 0, 0, 0);
}
