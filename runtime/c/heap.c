/*
** heap.c - memory and the garbage collector
** =========================================
**
** The heap is one range of addresses, reserved at startup, cut into blocks of
** 1 MB. A block is free, or used in one of three ways:
**
**     small   a processor's region (heap growing up, stack growing down),
**             or objects copied by the collector
**     large   the start of an object too big to be worth copying
**     more    the following blocks of such an object
**
** The collector stops all processors, copies every small object that can be
** reached into fresh blocks (Cheney's algorithm, so no recursion), marks the
** large ones in place, and frees the rest. It needs no maps of the stack or
** of the registers: every word there is tagged. See docs/VALUES.md.
**
** Compiled with -DGENERATIONAL, this file is another collector, made of the same parts (docs/GENERATIONS.md). What has survived a
** collection is `old`, and most collections leave old objects where they are: they look only for the new ones, from the roots and
** from those old objects that have been changed (STORE in vm.h). After Ungar, "Generation Scavenging", 1984. What is only for that one is
** in `if (GENERATIONS ...)`, or in a section of its own, and gcc leaves it out of the usual collector.
*/
#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <sys/mman.h>
#include <ucontext.h>
#include <unistd.h>
#include "compat.h"
#include "runtime.h"

#ifdef GENERATIONAL
enum { GENERATIONS = 1 };
# if defined REPLAY || defined EXPLORE
#  error "docs/REPLAY.md: only with the copying collector"
# endif
#else
enum { GENERATIONS = 0 };
#endif

#ifdef EXPLORE
#define HEAP_BLOCKS  ((size_t)1 << 9)                       /* 512 MB: nothing explored needs more, unless it is stuck */
#else
#define HEAP_BLOCKS  ((size_t)1 << 16)                      /* 64 GB of addresses, not of memory */
#endif

enum { FREE, SMALL, LARGE, MORE, STILL };                   /* STILL: see `copy_still` */

#define ALWAYS_INLINE  inline __attribute__((always_inline))        /* gcc finds some of the procedures below too large for that */

static struct {
    unsigned char use;                                      /* FREE... */
    unsigned char marked;                                   /* large or still: reached by this collection */
    unsigned char dirty;                                    /* free, but still holding memory */
    unsigned char old;                                      /* its objects have survived a collection (only with GENERATIONS) */
    word *end;                                              /* small or still: end of its objects; large: number of words */
} block[HEAP_BLOCKS];

/*
** What the collection in progress does with the objects of a block: nothing, as they are copies already;
** copy them; or mark them, as they are large. Nothing is looked up more often. So there is a byte for each block
** of all addresses, not just of the heap: static data stay where they are, too, and nobody has to ask first whether
** something is in the heap. The table is as large as a few of its pages, as the system makes the others only when they are written.
*/
enum { STAYS, MOVES, MARKS };
#define ADDRESS_BITS  48
#define BLOCK_SHIFT   __builtin_ctzl(BLOCK_BYTES)
static unsigned char *fates;                                /* for address 0 on */
static unsigned char *fate;                                 /* for block 0 on */
#define FATE_OF(w)    (fates[(word)(w) >> BLOCK_SHIFT])     /* w: a pointer, with its tag or without */

static word  *heap;                                         /* address of block 0 */
static size_t page_words;                                   /* of the system: see `struct constants` */
static size_t blocks_used, blocks_limit;                    /* collect when used reaches limit */
#ifdef GENERATIONAL
static size_t all_limit;                                    /* collect everything, not only new objects, when used reaches this */
static int all_next = 1;                                    /* or if this is set: at the next collection */
static int everything;                                      /* does the present collection do that? */
#else
# define all_limit  blocks_limit
enum { everything = 1 };
#endif
static size_t blocks_top;                                   /* no block beyond was ever used */
static size_t first_free;                                   /* no free block before this one */

#define STATIC_ROUNDS   4                                   /* ... and not before this many times the static data: see collect */
#define MINIMUM_BLOCKS  4                                   /* for each processor, never collect more often than every... */
#define USUAL_BLOCKS    16                                  /* and hardly ever more often than every...: see `space` */

/*
** A program that needs too much memory gets an error, which it can handle like others:
** the system would kill it, or somebody else. We never use more than `most_blocks`. As the
** next collection may have to copy everything, only half of them can be filled, with
** a reserve. What survives a collection may take 3/4 of that, and the rest is for whoever handles
** the error. If that does not free anything, there is another error when half of the
** rest is gone, and so on:
**
**     | what survives without an error | 1st error ... | 2nd ... | ... | last error | regions |
**     0                       may_survive()                         most_alive()   most_blocks / 2
**
** After each collection at least `spare` blocks can be allocated before the next one: whoever handles
** an error has that much, and a program that lives on just below the end does not copy everything
** for a few objects only. If the last error did not help either, the program ends: there is no room
** to raise another one.
*/
static size_t most_blocks;
static size_t enough;                                       /* error if more survives; rises only with an error */
static size_t spare;                                        /* so we copy at most 16 times what is allocated */

static pthread_mutex_t heap_lock = PTHREAD_MUTEX_INITIALIZER;   /* protects all of the above */

struct processor *processors[MAX_PROCESSORS];
int processor_count;
void (*visit_scheduler_roots)(void (*visit)(word *));

#define BLOCK_START(b)   (heap + (b) * BLOCK_WORDS)
#define IN_HEAP(p)       ((word)((char *)(p) - (char *)heap) < HEAP_BLOCKS * BLOCK_BYTES)
#define BLOCK_OF(p)      ((word)((char *)(p) - (char *)heap) / BLOCK_BYTES)

/* What can be alive, so that each processor has a region besides, and there is room for two times
** `spare`: until we see that it is too much, and after the last error. (However small the limit
** is, they must be able to do something.) */
static size_t most_alive(void)
{
    size_t half = most_blocks / 2, needed = processor_count + 2 * spare, least = 2 * processor_count;
    return half > needed + least ? half - needed : least;
}

static size_t may_survive(void) { return most_alive() - most_alive() / 4; }

static void *reserve(size_t bytes)                          /* addresses; memory comes when it is written */
{
    void *p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) fatal("cannot reserve address space for the heap");
    return p;
}

void heap_init(void)
{
    char *p = reserve((HEAP_BLOCKS + 1) * BLOCK_BYTES);
    heap = (word *)(((uintptr_t)p + BLOCK_BYTES - 1) & ~(uintptr_t)(BLOCK_BYTES - 1));
    fates = reserve((size_t)1 << (ADDRESS_BITS - BLOCK_SHIFT));
    fate = &FATE_OF(heap);
    blocks_limit = MINIMUM_BLOCKS;
    char *s = getenv("TOWER_MEMORY");
    size_t megabytes = s ? strtoul(s, NULL, 10) : 0;
    if (!megabytes) megabytes = (size_t)sysconf(_SC_PHYS_PAGES) / 2 * (size_t)sysconf(_SC_PAGESIZE) >> 20;
    most_blocks = (megabytes << 20) / BLOCK_BYTES;
    if (most_blocks > HEAP_BLOCKS) most_blocks = HEAP_BLOCKS;
    if (most_blocks < 16 * MINIMUM_BLOCKS) most_blocks = 16 * MINIMUM_BLOCKS;
    size_t least = ((size_t)4 << 20) / BLOCK_BYTES;         /* the report of an error takes that much */
    spare = most_blocks / 32 > least ? most_blocks / 32 : least;
    enough = may_survive();
    page_words = sysconf(_SC_PAGESIZE) / sizeof(word);
    add_constants(__start_tower_data, __stop_tower_data);
}

/* ---- Cards, with GENERATIONS ---------------------------------------------------- */

#ifdef GENERATIONAL
unsigned char card_of_generational_collector[CARDS];        /* see STORE in vm.h */
#define card  card_of_generational_collector

#define CARD_WORDS   (((size_t)1 << CARD_SHIFT) / sizeof(word))
#define BLOCK_CARDS  (BLOCK_WORDS / CARD_WORDS)
_Static_assert(HEAP_BLOCKS * BLOCK_CARDS <= CARDS, "two places of the heap must not have the same card");

/*
** A collection of new objects reads the marked cards of old blocks, from the start of the card on, wherever that is in an object. Every
** word says what it is, except in raw data. So strings, digits and boxes are at the other end of their block (`copy_raw`), and the
** cards from `raw` on are never read. What remains are raw doubles in records (RECORD_DOUBLE in word.h). Whoever scans such a
** record after it has been copied notes for each card that starts among them how many words to skip there.
*/
static struct {
    word *raw;                                              /* small: strings and so on, from here on */
    word *cards_end;                                        /* in this collection, look at the cards up to here */
    unsigned char skips;                                    /* is there anything in `skip`? */
} old_part[HEAP_BLOCKS];
static unsigned char skip[HEAP_BLOCKS * BLOCK_CARDS];       /* words, at most CARD_WORDS */

static __attribute__((noinline)) void note_raw_doubles(word *header)
{
    word *end = header + OBJECT_WORDS(*header);
    size_t c = (header - heap) / CARD_WORDS + 1;
    if (!IN_HEAP(header)) return;
    for (word *start = heap + c * CARD_WORDS; start < end; start += CARD_WORDS, c++) {
        skip[c] = (size_t)(end - start) < CARD_WORDS ? (size_t)(end - start) : CARD_WORDS;
        __atomic_store_n(&old_part[BLOCK_OF(start)].skips, 1, __ATOMIC_RELAXED);
    }
}

static void forget_cards(size_t b)                          /* of a block that is free now */
{
    memset(&card[CARD_NUMBER(BLOCK_START(b))], 0, BLOCK_CARDS);
    if (old_part[b].skips) memset(&skip[b * BLOCK_CARDS], 0, BLOCK_CARDS), old_part[b].skips = 0;
}

/* The first marked card from i on, or n. Most are not marked: look at 8 at once. */
static size_t marked_card(const unsigned char *c, size_t i, size_t n)
{
    for (word eight; i < n; i++) {
        while (i % 8 == 0 && i + 8 <= n && (memcpy(&eight, c + i, 8), eight == 0)) i += 8;
        if (i < n && c[i]) break;
    }
    return i;
}
#endif


/* ---- Blocks ------------------------------------------------------------------- */

/* Find n consecutive free blocks. The caller holds heap_lock, or the world is stopped. */
static size_t take_blocks(size_t n, int use)
{
    size_t b = first_free, run = 0;
    for (; run < n; b++) {
        if (b == HEAP_BLOCKS) fatal("out of memory");
        run = block[b].use == FREE ? run + 1 : 0;
    }
    b -= n;
    if (b == first_free) first_free = b + n;
    if (b + n > blocks_top) blocks_top = b + n;
    blocks_used += n;
    for (size_t i = 0; i < n; i++) {
        block[b + i].use = i ? MORE : use;
#ifdef GENERATIONAL
        block[b + i].old = 0;
        old_part[b + i].raw = BLOCK_START(b + i + 1);       /* nothing there yet */
#endif
    }
    return b;
}

static void free_block(size_t b)
{
    block[b].use = FREE;
    block[b].dirty = 1;
#ifdef GENERATIONAL
    forget_cards(b);
#endif
    blocks_used--;
    if (b < first_free) first_free = b;
}

/* Give the pages back to the system: when they are next touched, they are zeros. Only Linux says so of MADV_DONTNEED. */
static void forget_pages(void *p, size_t bytes)
{
#ifdef __linux__
    madvise(p, bytes, MADV_DONTNEED);
#else
    if (mmap(p, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) != p) fatal("out of memory");
#endif
}

/* Give the memory of free blocks beyond the first `keep` back to the system. */
static void release_memory(size_t keep)
{
    for (size_t b = 0; b < blocks_top; b++)
        if (block[b].use == FREE && block[b].dirty) {
            if (keep) { keep--; continue; }
            forget_pages(BLOCK_START(b), BLOCK_BYTES);
            block[b].dirty = 0;
        }
}


/* ---- Roots ----------------------------------------------------------------------- */

static word **roots;
static size_t root_count;

void add_root(word *place)
{
    roots = realloc(roots, (root_count + 1) * sizeof *roots);
    if (!roots) fatal("out of memory");
    roots[root_count++] = place;
}


/* ---- Constants ------------------------------------------------------------------- */

/*
** The pairs and vectors that are written in a program can be changed, and then they may refer to the heap. But hardly any program does that, and
** a large one has megabytes of them. So a collection looks only at the pages that somebody has written.
**
** The copying collector has no marks. So the system tells it: after a collection that has found nothing in a page, nobody may write there. The first who does
** gets a SIGSEGV, whose handler notes the page and allows it, and goes on: that takes some 3 microseconds, once. To look at a page takes a
** tenth of one. So if nobody writes there for WRITTEN_FOR collections, it is protected again: never more than twice the work of who knew
** in advance what will be written. Nothing happens before the first collection, and most programs end before that. (Appel and Li, "Virtual
** Memory Primitives for User Programs", 1991; Boehm, Demers and Shenker, "Mostly Parallel Garbage Collection", 1991, find so
** what has changed in the heap.) The system itself does not interrupt anybody, but refuses to write there. It never has to: strings and other raw data
** are not among these constants. Nor are the global variables, which every collection looks at.
**
** What shares a page with other data of the program cannot be protected, and is looked at each time.
**
** With GENERATIONS there are the marks of STORE. A page without one is left out, unless everything moves, and it refers to something.
*/
struct constants {
    struct constants *next;
    word *start, *end;
    word *first;                                            /* where the page begins that `start` is in */
    size_t pages;
    unsigned char state[];                                  /* for each page. Copying: 0 if it is protected, else for how many more collections it is not.
                                                            ** With GENERATIONS: does it refer to the heap? */
};
static struct constants *all_constants;
static size_t pages_read;                                   /* by all collections: for the statistics */
#define PAGE_BYTES   (page_words * sizeof(word))
#define WRITTEN_FOR  32

static word *page_start(struct constants *c, size_t i) { word *p = c->first + i * page_words; return p < c->start ? c->start : p; }
static word *page_end(struct constants *c, size_t i) { word *p = c->first + (i + 1) * page_words; return p > c->end ? c->end : p; }

/* The program's own, and those of each module when it is loaded. They refer to nothing in the heap yet. */
void add_constants(word *start, word *end)
{
    if (start >= end) return;
    word *first = (word *)((uintptr_t)start & ~(uintptr_t)(PAGE_BYTES - 1));
    size_t pages = ((end - first) + page_words - 1) / page_words;
    struct constants *c = malloc(sizeof *c + pages);
    if (!c) fatal("out of memory");
    *c = (struct constants){ .start = start, .end = end, .first = first, .pages = pages };
    memset(c->state, !GENERATIONS, pages);
    pthread_mutex_lock(&heap_lock);
    c->next = all_constants;
    __atomic_store_n(&all_constants, c, __ATOMIC_RELEASE);  /* `written_to` may be looking */
    pthread_mutex_unlock(&heap_lock);
}

/*
** Is there a pointer into the heap, or something that looks like one? Then we look again, word by word. An address less the start of the heap has
** nothing from bit HEAP_BITS on: so that less 1 is negative, only then. Two words at a time, 0.1 microseconds for a page; a loop
** that compares each word, as gcc compiles it, takes three times as long.
*/
#define HEAP_BITS  __builtin_ctzl(HEAP_BLOCKS * BLOCK_BYTES)
static ALWAYS_INLINE int refers_to_heap(const word *p, const word *end)
{
    typedef word two __attribute__((vector_size(16), aligned(8), may_alias));
    two found = { 0, 0 };
    word first = (word)heap, one = 0;
    for (; end - p >= 4; p += 4)
        found |= (((*(const two *)p - first) >> HEAP_BITS) - 1) | (((*(const two *)(p + 2) - first) >> HEAP_BITS) - 1);
    for (; p < end; p++) one |= ((*p - first) >> HEAP_BITS) - 1;
    return (found[0] | found[1] | one) >> 63;
}

#ifdef GENERATIONAL
/* Is there a mark? Take it away, unless it may be meant for an old object, whose card has the same number: `scan_cards` comes later. */
static int is_marked(struct constants *c, size_t i, int take)
{
    int marked = 0;
    for (word *p = page_start(c, i), *end = page_end(c, i); p < end; p = (word *)(((uintptr_t)p | (CARD_WORDS * sizeof(word) - 1)) + 1)) {
        size_t n = CARD_NUMBER(p), b = (n - CARD_NUMBER(heap)) % CARDS / BLOCK_CARDS;
        if (!card[n]) continue;
        marked = 1;
        if (take && (b >= HEAP_BLOCKS || block[b].use == FREE || !block[b].old)) card[n] = 0;
    }
    return marked;
}
#ifdef CHECK_HEAP
static int is_written(struct constants *c, size_t i) { return c->state[i] || is_marked(c, i, 0); }
#endif
static int must_scan(struct constants *c, size_t i) { return is_marked(c, i, 1) || (everything && c->state[i]); }
static int scanned(struct constants *c, size_t i, int refers) { c->state[i] = refers; return 0; }
static void protect_constants(struct constants *c, word *start, word *end) { (void)c, (void)start, (void)end; }
static void keep_handler(void) {}
#else
#ifdef CHECK_HEAP
static int is_written(struct constants *c, size_t i) { return c->state[i]; }
#endif
static int must_scan(struct constants *c, size_t i) { return c->state[i]; }

/* Shall it be protected now? */
static int scanned(struct constants *c, size_t i, int refers)
{
    int whole = page_end(c, i) - page_start(c, i) == (ptrdiff_t)page_words;
    if (refers || !whole) { c->state[i] = WRITTEN_FOR; return 0; }
    return --c->state[i] == 0;
}

struct sigaction segv_action;                               /* for a SIGSEGV that has nothing to do with this */

/* Somebody writes to a protected page. (Two at the same time: that does no harm.) */
void written_to(int signal, siginfo_t *info, void *context)
{
    int before = errno, ours = info->si_code == SEGV_ACCERR;
#if defined __x86_64__ && defined REG_ERR
    if (!(((ucontext_t *)context)->uc_mcontext.gregs[REG_ERR] & 2)) ours = 0;      /* not a write: that would happen again for ever */
#endif
    (void)context;
    word *p = info->si_addr;
    for (struct constants *c = ours ? __atomic_load_n(&all_constants, __ATOMIC_ACQUIRE) : NULL; c; c = c->next) {
        if (p < c->start || p >= c->end) continue;
        size_t i = (p - c->first) / page_words;
        __atomic_store_n(&c->state[i], WRITTEN_FOR, __ATOMIC_RELAXED);
        if (mprotect(c->first + i * page_words, PAGE_BYTES, PROT_READ | PROT_WRITE)) {
            /* The system has no room for one more range of addresses: then all of it, which needs fewer. */
            for (i = 0; i < c->pages; i++) __atomic_store_n(&c->state[i], WRITTEN_FOR, __ATOMIC_RELAXED);
            if (mprotect(c->first, c->pages * PAGE_BYTES, PROT_READ | PROT_WRITE)) break;
        }
        errno = before;
        return;
    }
    sigaction(signal, &segv_action, NULL);                  /* as without us: when we return, it happens again */
    if (info->si_code <= 0) raise(signal);                  /* unless somebody has sent it */
    errno = before;
}

#ifdef __SANITIZE_THREAD__
static int may_protect;                                     /* no: it stores what is atomic itself, holds locks then, and the handler would wait for them */
#else
static int may_protect = 1;                                 /* 2: and our handler is there */
#endif

static void protect_constants(struct constants *c, word *start, word *end)
{
    if (may_protect == 1) {
        struct sigaction action = { .sa_sigaction = written_to, .sa_flags = SA_SIGINFO | SA_ONSTACK };
        may_protect = sigaction(SIGSEGV, NULL, &segv_action) || sigaction(SIGSEGV, &action, NULL) ? 0 : 2;
    }
    if (!may_protect || mprotect(start, (end - start) * sizeof(word), PROT_READ))
        memset(&c->state[(start - c->first) / page_words], WRITTEN_FOR, (end - start) / page_words);
}

/* At each collection: if somebody else, as a library in C, handles SIGSEGV now, we do without. */
static void keep_handler(void)
{
    struct sigaction now;
    if (may_protect < 2 || (!sigaction(SIGSEGV, NULL, &now) && now.sa_sigaction == written_to)) return;
    may_protect = 0;
    for (struct constants *c = all_constants; c; c = c->next) {
        mprotect(c->first, c->pages * PAGE_BYTES, PROT_READ | PROT_WRITE);
        memset(c->state, WRITTEN_FOR, c->pages);
    }
}
#endif


/* ---- The collector ------------------------------------------------------------------ */

/*
** Several OS threads collect together: the processor that started the collection
** and those that stopped for it. Each is a `worker`, with a block of its own to
** copy into. Copied objects whose fields are still to be forwarded are `grey`:
** they are ranges of addresses, [scan, next) in the block being copied into, and
** those on the worker's stack `grey`. Workers with nothing left take ranges from
** `shared`, where others put some when they see that somebody is hungry.
**
** With GENERATIONS a worker goes on filling its block at the next collection, from both sides:
**
**     [ objects with pointers |  free  | strings and other raw data ]
**                      scan  next     end
*/
struct range { word *start, *end; };
struct ranges { struct range *at; size_t count, size; };

#define WAITING 16

struct worker {
    word *scan, *next, *end;                                /* the block being copied into */
    struct ranges grey;
    struct ranges holes;                                    /* room left in others, where something did not fit */
    word *waiting[WAITING];                                 /* grey words whose objects are on their way to the cache, */
    unsigned turn;                                          /* the oldest of them: see `scan_words` */
#ifdef GENERATIONAL
    size_t collection;                                      /* the last of everything when we got the block */
    size_t room;                                            /* what was free in it when `words_copied` was last correct */
#endif
};

static pthread_mutex_t collect_lock = PTHREAD_MUTEX_INITIALIZER;    /* for the following, and taking blocks */
static struct ranges shared;
static int working;                                         /* workers that may still find grey objects */
static int hungry;                                          /* workers looking at `shared` */
static int alone;                                           /* only one worker, also if others wake up: no need for atomic operations */

static void push_range(struct ranges *r, word *start, word *end)
{
    if (r->count == r->size) {
        r->at = realloc(r->at, (r->size = 2 * r->size + 64) * sizeof *r->at);
        if (!r->at) fatal("out of memory");
    }
    r->at[r->count++] = (struct range){ start, end };
}

static void push_grey(struct worker *w, word *start, word *end)
{
    if (__atomic_load_n(&hungry, __ATOMIC_RELAXED)) {
        pthread_mutex_lock(&collect_lock);
        push_range(&shared, start, end);
        pthread_mutex_unlock(&collect_lock);
    } else
        push_range(&w->grey, start, end);
}

/* The fields of a large object: in several ranges, for several workers. */
#define RANGE_WORDS 8192
static void push_large(struct worker *w, word *p, size_t words)
{
    if (HEADER_IS_RAW(*p)) return;
    for (size_t i = 0; i < words; i += RANGE_WORDS)
        push_grey(w, p + i, p + (words - i < RANGE_WORDS ? words : i + RANGE_WORDS));
}

/* The block we copy into shall look like any other. */
#ifdef GENERATIONAL
static size_t all_collections;                              /* of everything: how many there were */
static size_t words_copied;                                 /* since the program started */
#endif
static inline void close_block(struct worker *w)
{
    if (!w->next) return;
    size_t b = BLOCK_OF(w->end - 1);
    block[b].end = w->next;
#ifdef GENERATIONAL
    old_part[b].raw = w->end;
    __atomic_add_fetch(&words_copied, w->room - (w->end - w->next), __ATOMIC_RELAXED);
    w->room = w->end - w->next;
#endif
}

/*
** Large objects, like pieces of a deep stack, often do not fit into what is left of a block. We come
** back to that for smaller ones: otherwise the copy could take much more room than the original.
*/
static void change_block(struct worker *w, size_t n)
{
    close_block(w);
    if (w->scan < w->next) push_grey(w, w->scan, w->next);
    if ((size_t)(w->end - w->next) >= BLOCK_WORDS / 64) push_range(&w->holes, w->next, w->end);
    for (size_t i = w->holes.count; i-- > 0; ) {
        struct range hole = w->holes.at[i];
        if ((size_t)(hole.end - hole.start) < n) continue;
        w->holes.at[i] = w->holes.at[--w->holes.count];
        w->scan = w->next = hole.start, w->end = hole.end;
#ifdef GENERATIONAL
        w->room = hole.end - hole.start;
#endif
        return;
    }
    pthread_mutex_lock(&collect_lock);
    w->scan = w->next = BLOCK_START(take_blocks(1, SMALL));
    pthread_mutex_unlock(&collect_lock);
    w->end = w->next + BLOCK_WORDS;
#ifdef GENERATIONAL
    block[BLOCK_OF(w->next)].old = 1;
    w->room = BLOCK_WORDS;
#endif
}


/*
** Where we copy to: the fields of the worker, in registers while we scan. Whoever may change block writes them
** back before (`make_room`). Objects end at `limit` at the latest: SLACK words before the end, see `copy_words`.
*/
struct space { word *next, *limit; };
#define SLACK        7
#define SPACE_OF(w)  { (w)->next, (w)->end ? (w)->end - SLACK : NULL }

static ALWAYS_INLINE void make_room(struct worker *w, struct space *s, size_t n)
{
    if (LIKELY(s->next + n <= s->limit)) return;
    w->next = s->next;
    change_block(w, n + SLACK);
    *s = (struct space)SPACE_OF(w);
}

/* One instruction to load, one to store. */
static ALWAYS_INLINE void copy_two(word *to, const word *from) { memcpy(to, from, 2 * sizeof(word)); }

/*
** Most objects have so few words that a call of memcpy, or even a loop, would take longer than to copy them. So we copy four
** words, or eight, also if the object has less: what follows it there is ours, and still empty, and it does no harm to have
** read what follows it here. (But the sanitizers would complain.)
*/
#if defined __SANITIZE_THREAD__ || defined __SANITIZE_ADDRESS__
#define UP_TO(m, n)  0
#else
#define UP_TO(m, n)  LIKELY((n) <= (m))
#endif
static ALWAYS_INLINE void copy_words(word *to, const word *from, size_t n)
{
    if (UP_TO(4, n)) { copy_two(to, from), copy_two(to + 2, from + 2); return; }
    if (UP_TO(8, n)) { copy_two(to, from), copy_two(to + 2, from + 2), copy_two(to + 4, from + 4), copy_two(to + 6, from + 6); return; }
    if (n > 32) { memcpy(to, from, n * sizeof(word)); return; }
    if (n % 2) *to++ = *from++, n--;
#pragma GCC novector
    for (size_t i = 0; i < n; i += 2) copy_two(to + i, from + i);
}

/*
** A buffer or a vector of numbers lives long, or is garbage at once. To copy it each time costs more than all that it is used for. So when the first
** collection finds a raw object of 8 KB or more, it copies it to a block for such objects, and from then on it is only marked, as large ones are.
** The next ones fill up the same block. If less than half of what was put into a block is alive, the next collection copies it once more, so that not
** much is lost between them. (Not with GENERATIONS: there, what is old stays where it is anyway.)
*/
#define STILL_PLACES  128                                   /* in a block. Two objects never start in the same one: */
#define STILL_WORDS   (BLOCK_WORDS / STILL_PLACES)          /* none is smaller. (If one is made shorter later, it stays the only one there.) */
static struct { word reached[STILL_PLACES / 64]; size_t live; } still[HEAP_BLOCKS];     /* the places; words of those that are alive */
static word *still_next, *still_end;                        /* what is left of the last block; collect_lock */
#define PLACE_OF(p)     ((size_t)((p) - BLOCK_START(BLOCK_OF(p))) / STILL_WORDS)
#define PLACE_WORD(p)   still[BLOCK_OF(p)].reached[PLACE_OF(p) / 64]
#define PLACE_BIT(p)    ((word)1 << PLACE_OF(p) % 64)

static __attribute__((noinline)) word copy_still(word *p, word first, size_t n)
{
    pthread_mutex_lock(&collect_lock);
    if (!still_next || still_next + n > still_end) {
        size_t new = take_blocks(1, STILL);
        still_next = BLOCK_START(new), still_end = still_next + BLOCK_WORDS;
        memset(&still[new], 0, sizeof still[new]);
    }
    word *to = still_next;
    size_t b = BLOCK_OF(to);
    block[b].end = still_next += n;
    __atomic_store_n(&block[b].marked, 1, __ATOMIC_RELAXED);
    __atomic_fetch_or(&PLACE_WORD(to), PLACE_BIT(to), __ATOMIC_RELAXED);
    __atomic_add_fetch(&still[b].live, n, __ATOMIC_RELAXED);
    pthread_mutex_unlock(&collect_lock);
    to[0] = first;
    memcpy(to + 1, p + 1, (n - 1) * sizeof(word));
    word v = TAG_PTR(to, TAG_OBJECT);
    if (!__atomic_compare_exchange_n(p, &first, v, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
        __atomic_sub_fetch(&still[b].live, n, __ATOMIC_RELAXED);    /* somebody else was faster: ours is garbage */
        return first;
    }
#ifdef REPLAY
    if (UNLIKELY(replay_header) && first == replay_header) replay_copied(to, p);
#endif
    return v;
}

static void mark_still(word *p)
{
    size_t b = BLOCK_OF(p);
    if (__atomic_fetch_or(&PLACE_WORD(p), PLACE_BIT(p), __ATOMIC_RELAXED) & PLACE_BIT(p)) return;
    __atomic_add_fetch(&still[b].live, OBJECT_WORDS(*p), __ATOMIC_RELAXED);
    __atomic_store_n(&block[b].marked, 1, __ATOMIC_RELAXED);
}

/* Before a collection: what shall it do with this block? */
static int fate_of_still(size_t b)
{
    int last = still_next && b == BLOCK_OF(still_next - 1), half_empty = 2 * still[b].live < (size_t)(block[b].end - BLOCK_START(b));
    if (last && half_empty) still_next = NULL;
    memset(&still[b], 0, sizeof still[b]);
    return half_empty ? MOVES : MARKS;
}

/* The object that v points to is large: it stays, but is scanned, too. */
static __attribute__((noinline)) void mark_large(struct worker *w, word v)
{
    word *p = UNTAG_PTR(v, TAG_OF(v));
    size_t b = BLOCK_OF(p);
    if (block[b].use == STILL) { mark_still(p); return; }
    if (!__atomic_exchange_n(&block[b].marked, 1, __ATOMIC_RELAXED)) push_large(w, p, (size_t)block[b].end);
}

/* Does what the pointer v leads to move? If it is large, it is only marked. */
static ALWAYS_INLINE int moves(struct worker *w, word v)
{
    unsigned f = FATE_OF(v);
    if (f == MOVES) return 1;
    if (UNLIKELY(f == MARKS)) mark_large(w, v);
    return 0;
}

/*
** Copying. The first word of an object that has moved says where to: for a pair it is MOVED_TO(address); for
** others, the new value, as a pointer cannot be mistaken for a header.
**
** Two workers may come to the same object. Both copy it, then try to put the new
** address in the old object. The one who is late takes back its copy. A worker that is `alone` need not ask: the
** following is compiled twice, for this case and for the other.
*/
static ALWAYS_INLINE int claim(word *p, word *first, word moved, int alone)
{
    if (alone) { *p = moved; return 1; }
    return __atomic_compare_exchange_n(p, first, moved, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

/* With GENERATIONS, strings and other raw data go to the other end of the block. There is no room behind them for words too many. */
static ALWAYS_INLINE word copy_raw(struct worker *w, struct space *s, word *p, word first, size_t n, int alone)
{
    word *to = w->end - n, v = TAG_PTR(to, TAG_OBJECT);
    to[0] = first;
    if (n == FLONUM_WORDS) to[1] = p[1]; else memcpy(to + 1, p + 1, (n - 1) * sizeof(word));
    if (!claim(p, &first, v, alone)) return first;
    w->end = to;
    s->limit = to - SLACK;
    return v;
}

static ALWAYS_INLINE word copy_object(struct worker *w, struct space *s, word *p, int alone)
{
    word first = __atomic_load_n(p, __ATOMIC_ACQUIRE);
    if (!IS_HEADER(first)) return first;
    size_t n = HEADER_COUNT(first);
    if (HEADER_KIND(first) == KIND_STRING) n = BYTES_TO_WORDS(n);
    if (UNLIKELY(n >= STILL_WORDS) && !GENERATIONS && HEADER_IS_RAW(first)) return copy_still(p, first, 1 + n);
    make_room(w, s, 1 + n);
    if (GENERATIONS && HEADER_IS_RAW(first)) return copy_raw(w, s, p, first, 1 + n, alone);
    word *to = s->next, v = TAG_PTR(to, TAG_OBJECT);
    to[0] = first;
    copy_words(to + 1, p + 1, n);
    if (!claim(p, &first, v, alone)) return first;
    s->next = to + 1 + n;
#ifdef REPLAY
    if (UNLIKELY(replay_header) && first == replay_header) replay_copied(to, p);
#endif
    return v;
}

/*
** After a pair comes what is in its cdr, if that is a pair: so lists lie in order, and next to each other are
** pairs that programs read one after the other. We stop at the end of a block, as others may already
** be scanning the pairs in there.
*/
static ALWAYS_INLINE word copy_list(struct worker *w, struct space *s, word *p, int alone)
{
    word first = __atomic_load_n(p, __ATOMIC_ACQUIRE);
    if (IS_MOVED(first)) return TAG_PTR(MOVED_ADDRESS(first), TAG_PAIR);
    make_room(w, s, PAIR_WORDS);
    word *start = s->next, *to = start, *last = s->limit - PAIR_WORDS;
    for (;;) {
        word rest = p[1];
        to[0] = first, to[1] = rest;
        if (!claim(p, &first, MOVED_TO(to), alone)) break;
#ifdef REPLAY
        if (UNLIKELY(replay_header)) replay_copied(to, p);
#endif
        to += PAIR_WORDS;
        if (!IS_PAIR(rest) || to > last || !moves(w, rest)) goto done;
        p = UNTAG_PTR(rest, TAG_PAIR);
        first = __atomic_load_n(p, __ATOMIC_ACQUIRE);
        if (IS_MOVED(first)) break;
        to[-1] = TAG_PTR(to, TAG_PAIR);                     /* the cdr before */
    }
    /* Somebody else has copied p. */
    if (to == start) return TAG_PTR(MOVED_ADDRESS(first), TAG_PAIR);
    to[-1] = TAG_PTR(MOVED_ADDRESS(first), TAG_PAIR);
  done:
    s->next = to;
    return TAG_PTR(start, TAG_PAIR);
}

static ALWAYS_INLINE word copy(struct worker *w, struct space *s, word v, int alone)
{
    return IS_PAIR(v) ? copy_list(w, s, UNTAG_PTR(v, TAG_PAIR), alone) : copy_object(w, s, UNTAG_PTR(v, TAG_OBJECT), alone);
}

/* The new value of word v. */
static word forward(struct worker *w, word v)
{
    if (!IS_POINTER(v) || !moves(w, v)) return v;
    struct space s = SPACE_OF(w);
    v = copy(w, &s, v, alone);
    w->next = s.next;
    return v;
}

/*
** Forward all words from p to end: whole objects, or fields of one; returns where it stopped, which may be
** beyond the end, if there is a string. The collector spends most of its time here. If gcc does not put `copy` into it, it takes 1.2 to 1.5 times as long.
**
** Much of that is waiting for memory. So we ask for the object that a word points to, let the word wait in a
** queue, and copy meanwhile what the oldest word there points to.
**
** While a word waits, nobody else may forward it: what it points to then would be copied again.
**
** A worker that is alone goes on with what it has copied meanwhile, and then with what the youngest word in the queue points to.
** Others come back for that, to see if somebody is hungry (`work_on`).
*/
static ALWAYS_INLINE word *scan_words(struct worker *w, word *p, word *end, int alone)
{
    struct space s = SPACE_OF(w);
    unsigned turn = w->turn;
    for (;;) {
        if (UNLIKELY(p >= end)) {
            if (!alone) break;
            if (w->scan == s.next) {
                word **youngest = &w->waiting[(turn + WAITING - 1) % WAITING], *place = *youngest;
                if (!place) break;
                turn = youngest - w->waiting;
                *youngest = NULL;
                *place = copy(w, &s, *place, 1);
            }
            p = w->scan, end = w->scan = s.next;
            continue;
        }
        word v = *p;
        if (IS_POINTER(v)) {
            if (moves(w, v)) {
                __builtin_prefetch((void *)v);
                word **oldest = &w->waiting[turn], *place = *oldest;
                turn = (turn + 1) % WAITING;
                *oldest = p;
                if (LIKELY(place != NULL)) *place = copy(w, &s, *place, alone);
            }
        } else if (UNLIKELY(HEADER_IS_RAW(v))) {
#ifdef GENERATIONAL
            note_raw_doubles(p);
#endif
            p += OBJECT_WORDS(v);
            continue;
        }
        p++;
    }
    w->turn = turn;
    w->next = s.next;
    return p;
}

/* This one has scanned more at the end than it was asked for: where it stopped means nothing. */
static __attribute__((noinline)) void scan_alone(struct worker *w, word *p, word *end) { scan_words(w, p, end, 1); }
static __attribute__((noinline)) word *scan_with_others(struct worker *w, word *p, word *end) { return scan_words(w, p, end, 0); }

/* Nothing else is grey: copy what the youngest word in the queue points to. Was there one? */
static int copy_waiting(struct worker *w)
{
    for (int i = 0; i < WAITING; i++) {
        w->turn = (w->turn + WAITING - 1) % WAITING;
        word **youngest = &w->waiting[w->turn], *place = *youngest;
        if (!place) continue;
        *youngest = NULL;
        *place = forward(w, *place);
        return 1;
    }
    return 0;
}

/* Take a range from the shared ones, waiting for some as long as others work. */
static int take_shared(struct range *r)
{
    int found = 0;
    pthread_mutex_lock(&collect_lock);
    working--;
    __atomic_add_fetch(&hungry, 1, __ATOMIC_RELAXED);
    while (!(found = shared.count > 0) && working > 0) {
        pthread_mutex_unlock(&collect_lock);
        for (int i = 0; i < 32; i++) PAUSE();
        pthread_mutex_lock(&collect_lock);
    }
    if (found) *r = shared.at[--shared.count], working++;
    __atomic_sub_fetch(&hungry, 1, __ATOMIC_RELAXED);
    pthread_mutex_unlock(&collect_lock);
    return found;
}

/*
** Give some of our work to those who have none: another range, or else the second half of this one. It must not
** begin inside of a string, as only headers tell what is no pointer: so we walk to the middle.
*/
#define PIECE  64                                           /* words we scan before looking if somebody is hungry */
static void share(struct worker *w, struct range *r)
{
    struct range given;
    if (w->grey.count) given = w->grey.at[--w->grey.count];
    else if (r->end - r->start > PIECE) {
        word *middle = r->start;
        while (middle < r->start + (r->end - r->start) / 2)
            middle += HEADER_IS_RAW(*middle) ? OBJECT_WORDS(*middle) : 1;
        if (middle == r->end) return;
        given = (struct range){ middle, r->end };
        r->end = middle;
    } else return;
    pthread_mutex_lock(&collect_lock);
    push_range(&shared, given.start, given.end);
    pthread_mutex_unlock(&collect_lock);
}

#ifdef GENERATIONAL
/*
** The fields of old objects that may point to new ones: those in marked cards. Workers take one block after the
** other. Afterwards nothing new is left, so we remove the marks.
*/
static size_t next_block, end_block;                        /* blocks_top grows meanwhile */

static void scan_cards(struct worker *w)
{
    for (size_t b; (b = __atomic_fetch_add(&next_block, 1, __ATOMIC_RELAXED)) < end_block; ) {
        word *start = BLOCK_START(b), *end = old_part[b].cards_end;
        unsigned char *c = &card[CARD_NUMBER(start)];
        size_t n = end > start ? (end - start + CARD_WORDS - 1) / CARD_WORDS : 0;
        for (size_t i = 0; (i = marked_card(c, i, n)) < n; i++) {
            word *from = start + i * CARD_WORDS + skip[b * BLOCK_CARDS + i], *to = i + 1 < n ? start + (i + 1) * CARD_WORDS : end;
            c[i] = 0;
            if (from >= to) continue;
            if (alone) scan_alone(w, from, to); else scan_with_others(w, from, to);
        }
    }
}

/* When everything is collected, the blocks we were filling will be freed, too. */
static void begin_work(struct worker *w)
{
    if (w->collection == all_collections) return;
    w->collection = all_collections;
    w->scan = w->next = w->end = NULL;
    w->holes.count = 0;
}
#endif

/* Scan what is grey, which may copy more, until nobody has anything left. */
static void work_on(struct worker *w)
{
    struct range r;
#ifdef GENERATIONAL
    scan_cards(w);
#endif
    for (;;) {
        if (w->scan < w->next) {
            r = (struct range){ w->scan, w->next };
            w->scan = w->next;                              /* before scanning: it may change block */
        } else if (w->grey.count)
            r = w->grey.at[--w->grey.count];
        else if (copy_waiting(w))
            continue;
        else if (!take_shared(&r))
            break;
        if (alone) scan_alone(w, r.start, r.end);
        else while (r.start < r.end) {
            if (UNLIKELY(__atomic_load_n(&hungry, __ATOMIC_RELAXED))) share(w, &r);
            r.start = scan_with_others(w, r.start, r.end - r.start < PIECE ? r.end : r.start + PIECE);
        }
    }
    close_block(w);
    if (GENERATIONS) return;
    w->scan = w->next = w->end = NULL;
    w->holes.count = 0;
}

static void new_region(struct processor *P)
{
    size_t b = take_blocks(1, SMALL);
    __atomic_store_n(&P->low, BLOCK_START(b), __ATOMIC_RELAXED);     /* host_enter may be looking if there is one */
    P->hp = P->low;
    P->high = P->sp = P->low + BLOCK_WORDS;
    block[b].end = P->low;                                  /* no objects yet: see close_region */
}

/* Make a region look like any block, full of objects: the space between heap
** and stack becomes a string, and the stack a continuation, which we return
** (#f if the stack is empty). */
static word close_region(struct processor *P)
{
    P->allocated += P->hp - P->low;
    word stack = P->sp < P->high ? capture(P) : FALSE;
    if (P->hp < P->high) *P->hp = HEADER(KIND_STRING, (P->high - P->hp - 1) * sizeof(word));
    block[BLOCK_OF(P->low)].end = P->low + BLOCK_WORDS;
    return stack;
}

/*
** The stack leads to frames that are still in older continuations, each time from some place in them on. What is before that place has been
** returned to: nobody needs it, but it would be copied with the rest, and with it all that it refers to; for as long as
** the frames below wait, and that may be as long as the program runs. So put the frames that are left behind those of the stack, in an object of
** their own. That is no more work than to copy them where they are. Only a very deep stack stays as it is.
**
** With GENERATIONS, the older continuations stay in memory until everything is collected. So a collection of new objects does not join them:
** a deep stack would be copied each time. Then there can be a long chain of them, and the first may be needed whole, but not those after it.
*/
static int frames_left_behind(word stack)
{
    for (size_t words = 0; words <= BLOCK_WORDS / 2; ) {
        word *last = STACK_IMAGE(stack) + IMAGE_WORDS(stack) - UNDERFLOW_WORDS;
        words += IMAGE_WORDS(stack);
        if (IMAGE_WORDS(stack) < UNDERFLOW_WORDS || last[0] != CODE(rt_underflow)) return 0;
        if (UNFIX(last[2]) > 0) return 1;
        stack = last[1];
    }
    return 0;
}

static word without_old_frames(word stack)
{
    if (GENERATIONS && !frames_left_behind(stack)) return stack;
    word *from = STACK_IMAGE(stack), *to = NULL, *p = NULL;
    size_t n = IMAGE_WORDS(stack), b = 0;
    for (;;) {
        word *last = from + n - UNDERFLOW_WORDS;
        int leads_on = n >= UNDERFLOW_WORDS && last[0] == CODE(rt_underflow);
        size_t offset = leads_on ? UNFIX(last[2]) : 0, rest = leads_on ? IMAGE_WORDS(last[1]) - offset : 0;
        if (!to) {
            if ((!GENERATIONS && offset == 0) || n + rest > BLOCK_WORDS / 2) return stack;
            b = take_blocks(1, SMALL);
            to = BLOCK_START(b), p = to + 2;
        }
        leads_on = (GENERATIONS ? leads_on : offset > 0) && (size_t)(p - to) + n + rest <= BLOCK_WORDS / 2;
        if (leads_on) n -= UNDERFLOW_WORDS;
        memcpy(p, from, n * sizeof(word));
        p += n;
        if (!leads_on) break;
        from = STACK_IMAGE(last[1]) + offset, n = rest;
    }
    to[0] = HEADER(KIND_CONTINUATION, p - to - 1);
    to[1] = OBJECT_FIELD(stack, 1);
    block[b].end = p;
    return TAG_PTR(to, TAG_OBJECT);
}

#ifdef CHECK_HEAP
/*
** For debugging: is every word of the heap valid? Objects follow each other in
** small blocks, so we can note where each one starts, and then verify that all
** pointers lead to such a place.
*/
static unsigned char *starts;                               /* a bit for each word of the heap */

#ifdef GENERATIONAL
/* Would a collection of new objects miss that the word at this place, w, points to one? */
static int is_missed(word *at, word w)
{
    word *p = UNTAG_PTR(w, TAG_OF(w));
    return IS_POINTER(w) && IN_HEAP(p) && !block[BLOCK_OF(p)].old && !(IN_HEAP(at) && !block[BLOCK_OF(at)].old) && !card[CARD_NUMBER(at)];
}

/* STORE_UNMARKED in vm.h. (That an object is in a new block does not say yet that there was no space test: the check of the heap may.) */
void check_unmarked(word *place, word v, const char *segment)
{
    if (!is_missed(place, v)) return;
    fprintf(stderr, "%s: a store of %lx into an old object, or a constant, without a mark\n", segment, (long)v);
    abort();
}
#endif

static void check_word(const char *when, word *at, word w)
{
    word tag = TAG_OF(w), *p = UNTAG_PTR(w, tag);
    if (w == UNUSED) fprintf(stderr, "heap check %s collection: an unused register was saved, in word %p\n", when, (void *)at), abort();
    if ((tag != TAG_PAIR && tag != TAG_OBJECT) || !IN_HEAP(p)) return;
    size_t i = p - heap, b = BLOCK_OF(p);
    if (block[b].use == LARGE ? p == BLOCK_START(b) : (block[b].use == SMALL || block[b].use == STILL) && (starts[i / 8] >> i % 8 & 1)
        && IS_HEADER(*p) == (tag == TAG_OBJECT)) {
#ifdef GENERATIONAL
        if (IN_HEAP(at) && is_missed(at, w)) fprintf(stderr, "heap check %s collection: word %p, in an old object, points to something new, without a mark\n", when, (void *)at), abort();
#endif
        return;
    }
    fprintf(stderr, "heap check %s collection: bad pointer %lx in word %p of block %zu (use %d)\n",
            when, (long)w, (void *)at, BLOCK_OF(at), block[BLOCK_OF(at)].use);
    abort();
}

/* The objects from p to end: note where they start (pass 0), check their words (pass 1). */
static void check_objects(const char *when, int pass, word *p, word *end)
{
    while (p < end) {
        size_t n = IS_HEADER(*p) ? OBJECT_WORDS(*p) : PAIR_WORDS, i = p - heap;
        if (pass == 0) starts[i / 8] |= 1 << i % 8;
        else
            for (size_t j = 0; j < n; j++)                  /* raw contents may be a part only: see RECORD_DOUBLE */
                if (HEADER_IS_RAW(p[j])) j += OBJECT_WORDS(p[j]) - 1;
                else check_word(when, p + j, p[j]);
        p += n;
    }
}

/* No page that a collection leaves out may refer to the heap. */
static void check_constants(const char *when, struct constants *c)
{
    for (size_t i = 0; i < c->pages; i++) {
        int seen = is_written(c, i);
        for (word *p = page_start(c, i); p < page_end(c, i); p++) {
            if (HEADER_IS_RAW(*p)) fprintf(stderr, "heap check: raw data among the pairs and vectors of the program, in word %p\n", (void *)p), abort();
            if (!seen && IN_HEAP(*p)) fprintf(stderr, "heap check: a constant refers to the heap, and nobody has seen that, in word %p\n", (void *)p), abort();
            check_word(when, p, *p);
        }
    }
}

static void check_heap(const char *when)
{
    size_t bytes = HEAP_BLOCKS * BLOCK_WORDS / 8;
    if (!starts) starts = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    forget_pages(starts, bytes);
    for (int pass = 0; pass < 2; pass++)
        for (size_t b = 0; b < blocks_top; b++) {
            if (block[b].use != SMALL && block[b].use != LARGE && block[b].use != STILL) continue;
            word *p = BLOCK_START(b);
            check_objects(when, pass, p, block[b].use == LARGE ? p + (size_t)block[b].end : block[b].end);
#ifdef GENERATIONAL
            if (block[b].use == SMALL) check_objects(when, pass, old_part[b].raw, p + BLOCK_WORDS);
#endif
        }
    for (int i = 0; i < processor_count; i++)
        for (word *p = processors[i]->sp; p < processors[i]->high; p++) check_word(when, p, *p);
    for (size_t i = 0; i < root_count; i++) check_word(when, roots[i], *roots[i]);
    for (struct constants *c = all_constants; c; c = c->next) check_constants(when, c);
}
#else
#define check_heap(when)  ((void)0)
#endif

static _Thread_local struct worker worker;
static int collecting, helpers;                             /* protected by heap_lock */
static pthread_cond_t stopped = PTHREAD_COND_INITIALIZER, resumed = PTHREAD_COND_INITIALIZER;

/* We write only what changes: a thread that calls C may be looking at the state of its call meanwhile (host_enter). */
static void forward_place(word *place)
{
    word v = forward(&worker, *place);
    if (v != *place) *place = v;
}

/* Constants that refer to the heap: only what has been written, see above. */
static void scan_constants(struct constants *c)
{
    word *quiet = NULL;                                     /* the first of the pages just before this one that shall be protected */
    for (size_t i = 0; i < c->pages; i++) {
        word *start = page_start(c, i), *end = page_end(c, i);
        int protect = 0;
        if (must_scan(c, i)) {
            int refers = 0;
            pages_read++;
            for (word *p = start, *next; p < end; p = next) {
                next = end - p < 64 ? end : p + 64;
                if (!refers_to_heap(p, next)) continue;
                refers = 1;
                scan_with_others(&worker, p, next);         /* also if we are alone: it leaves the last objects in the queue */
            }
            protect = scanned(c, i, refers);
        }
        if (protect && !quiet) quiet = start;
        if (!protect && quiet) protect_constants(c, quiet, start), quiet = NULL;
    }
    if (quiet) protect_constants(c, quiet, page_end(c, c->pages - 1));
}

/* When everything reachable has been copied: the new value of object v, or 0 if it was not reached. */
static word survivor(word v)
{
    word *p = UNTAG_PTR(v, TAG_OBJECT);
    if (!IN_HEAP(p) || fate[BLOCK_OF(p)] == STAYS) return v;
    if (block[BLOCK_OF(p)].use == LARGE) return block[BLOCK_OF(p)].marked ? v : 0;
    if (fate[BLOCK_OF(p)] == MARKS) return PLACE_WORD(p) & PLACE_BIT(p) ? v : 0;
    return IS_HEADER(*p) ? 0 : *p;
}

#ifdef REPLAY
/* The same for any value. */
static word new_value(word v)
{
    if (TAG_OF(v) == TAG_OBJECT) return survivor(v);
    if (TAG_OF(v) != TAG_PAIR) return v;
    word *p = UNTAG_PTR(v, TAG_PAIR);
    if (!IN_HEAP(p) || fate[BLOCK_OF(p)] == STAYS) return v;
    return IS_MOVED(*p) ? TAG_PTR(MOVED_ADDRESS(*p), TAG_PAIR) : 0;
}
#endif

#ifdef GENERATIONAL
/*
** After a collection. The next one looks at new objects only, if `space` blocks can still be allocated before everything must be collected.
**
** That is not always worth it. To collect everything costs `live_then` for each `distance` that is allocated; to collect what is new costs what survives, and half as
** much later, when everything is collected, as that comes earlier. If this is more, new objects do not die at once. But do they die soon, or stay? The
** last collection of everything knows, if something had got old since the one before: is more than half of that dead? If so, the next collection is of everything, and only
** after the one after it we try again. If not, the program is building something that stays: to look at all of it again would find nothing, and take
** the memory of the other collector, and its pauses.
**
** Values of C that nobody refers to any more are found by collections of everything only, if they are old. They may hold much more
** than our memory; so if there are any, such a collection comes some day, however little gets old.
*/
static size_t allocated, used_before;                       /* blocks, since the last collection of everything; used after the last one */
static size_t round_allocated, words_before;                /* blocks, since the last collection; words copied before it */
static size_t live_then, distance;                          /* used after the last collection of everything, and what could be allocated until the next one */
static void plan_generations(size_t space)
{
    static int in_vain, die_later;
    size_t survived = (words_copied - words_before) / BLOCK_WORDS;
    if (everything) {
        if (used_before > live_then + live_then / 8 + 1) die_later = blocks_used < live_then + (used_before - live_then) / 2;    /* else too little got old to tell */
        live_then = blocks_used, distance = all_limit > blocks_used ? all_limit - blocks_used : 0;
    }
    int skip = everything && in_vain;
    in_vain = !everything && die_later && 3 * survived * distance > 2 * live_then * round_allocated;
    all_next = in_vain || skip || blocks_used + space >= all_limit || (allocated > 4 * all_limit && host_values_managed());
    blocks_limit = all_next ? all_limit : blocks_used + space;
    used_before = blocks_used;
    words_before = words_copied;
}
#endif

/* All other processors are stopped, and we, P, hold heap_lock. */
static void collect(struct processor *P, int nobody_helps)
{
#ifdef GENERATIONAL
    round_allocated = blocks_used - used_before;
    allocated = everything ? 0 : allocated + round_allocated;
#endif
    word *stacks = malloc(processor_count * sizeof(word));
    if (!stacks) fatal("out of memory");
    for (int i = 0; i < processor_count; i++) {
        stacks[i] = close_region(processors[i]);
        if (stacks[i] != FALSE && everything) stacks[i] = without_old_frames(stacks[i]);
    }
    check_heap("before");
    for (size_t b = 0; b < blocks_top; b++) {
        block[b].marked = 0;
        fate[b] = block[b].use == SMALL ? MOVES : block[b].use == LARGE ? MARKS : block[b].use == STILL ? fate_of_still(b) : STAYS;
    }
#ifdef GENERATIONAL
    all_collections += everything;
    begin_work(&worker);
    word *end = NULL;                                       /* of the large object we are in, if it can point to new ones */
    for (size_t b = 0; b < blocks_top; b++) {
        word *start = BLOCK_START(b);
        int look = block[b].use != FREE && block[b].old && !everything;
        if (look) fate[b] = STAYS;
        if (block[b].use == LARGE) end = HEADER_IS_RAW(*start) ? NULL : start + (size_t)block[b].end;
        old_part[b].cards_end = !look ? NULL : block[b].use == SMALL ? block[b].end : end < start + BLOCK_WORDS ? end : start + BLOCK_WORDS;
    }
    next_block = 0, end_block = blocks_top;
#endif
    alone = nobody_helps;

    for (int i = 0; i < processor_count; i++) {
        forward_place(&stacks[i]);
        forward_place(&processors[i]->dynamic);
        memset(processors[i]->found, 0, sizeof processors[i]->found);
        forward_place(&processors[i]->thread);
    }
    for (size_t i = 0; i < root_count; i++) forward_place(roots[i]);
    if (visit_scheduler_roots) visit_scheduler_roots(forward_place);
    host_visit_roots(forward_place);
    for (word *s = __start_tower_symbols; s < __stop_tower_symbols; s += 1 + SYMBOL_FIELDS) forward_place(s + 1);     /* the value */
    visit_module_values(forward_place);
    keep_handler();
    for (struct constants *c = all_constants; c; c = c->next) scan_constants(c);

    /* Let the others help. */
    working = 1;
    collecting = 1;
    pthread_cond_broadcast(&resumed);
    pthread_mutex_unlock(&heap_lock);
    work_on(&worker);
    pthread_mutex_lock(&heap_lock);
    collecting = 0;
    while (helpers) pthread_cond_wait(&stopped, &heap_lock);
    host_values_survive(survivor);
#ifdef REPLAY
    replay_collected(new_value);
#endif

    /* Free what was not reached. */
    int dead = 0;                                           /* is the large object we are in? */
    size_t alive = 0;                                       /* words, what is large by whole blocks. Not what is still: it costs nothing next time */
    for (size_t b = 0; b < blocks_top; b++) {
        if (block[b].use == FREE) continue;
        if (block[b].use != MORE) dead = fate[b] == MOVES || (fate[b] == MARKS && !block[b].marked);
        if (dead) {
            if (still_next && b == BLOCK_OF(still_next - 1)) still_next = NULL;
            free_block(b);
        }
        else {
            alive += block[b].use == SMALL ? (size_t)(block[b].end - BLOCK_START(b)) : block[b].use == STILL ? 0 : BLOCK_WORDS;
            if (GENERATIONS) block[b].old = 1;              /* now it points to nothing new */
        }
        fate[b] = STAYS;
    }

    size_t live = blocks_used;
    for (int i = 0; i < processor_count; i++) {
        new_region(processors[i]);
        if (stacks[i] != FALSE) push_underflow(processors[i], stacks[i], 0);
    }
    check_heap("after");
    free(stacks);
    /* Collect again when twice as much has been allocated as is alive now; or if that is not much, up to 64 times as much, but not more than
    ** the usual. If hardly anything is alive, a collection costs nothing, and it is best to stay in the cache of the processor, with the
    ** least. But a few hundred KB, which a program with tables or a large library soon has, cost as much as allocating 4 MB. */
    size_t space = 64 * alive / BLOCK_WORDS + 1, least = MINIMUM_BLOCKS * processor_count, usual = USUAL_BLOCKS * processor_count;
    if (space > usual) space = usual;
    if (space < least) space = least;
    static size_t more;
#ifdef GENERATIONAL
    size_t new = space;                                     /* the next round of new objects */
    if (!everything) { more += processor_count; plan_generations(new); return; }        /* some of what is old may be garbage: only when all is collected can we tell */
#endif
    /* From some MB on a collection costs what is alive, and we have as many of them as `space` goes into what is allocated. To have twice as many costs
    ** time, to have half as many costs memory; and the best compromise is proportional to the square root of what is alive (Kirisame, Shenoy and
    ** Panchekha, "Optimal Heap Limits for Reducing Browser Memory Use", 2022): 1 MB for each processor: the usual; 4 MB: twice as much; 64 MB:
    ** eight times as much, which is 2 * live. From there on that is the rule, so that we never copy more than half of what is allocated.
    ** But memory that is new from the system costs as much as what one collection less saves: so we take only one block more for each
    ** collection, and a program that ends soon has not paid for what it could not use. */
    if (space == usual) {
        while (space < usual + more && space / 8 * space < usual * USUAL_BLOCKS / 8 * (alive / BLOCK_WORDS)) space++;
        more = space - usual + processor_count;
    }
    if (space < 2 * live) space = 2 * live;
#ifdef GENERATIONAL
    if (space < 2 * new) space = 2 * new;                   /* else a program with little data collects everything every second time */
#endif
    all_limit = blocks_used + space;
    size_t most = most_alive(), may = may_survive();
    if (live > most && enough >= most && MAY_END(live > most_blocks)) fatal(NO_MEMORY);     /* after the last error */
    size_t next = live > most ? most : live > may ? live + (most - live) / 2 : may;
    if (live > enough) {
        enough = next;
#ifdef REPLAY
        replay_exhausted();
#else
        P->exhausted = 1;
#endif
    } else if (enough > next) enough = next;                  /* some of it has died */
    /* Collect before everything is full, so that there is an error first; but what is left
    ** must be used, also if that takes a collection for every few blocks. */
    size_t last = enough + (most - enough) / 2;
    if (last < blocks_used + spare) last = blocks_used + spare;
    if (all_limit > last) all_limit = last;
    /* Until the end of the next collection we will need this much: what is allocated before it, and
    ** what it copies. If it was more before, it may soon be more again, and memory from the system
    ** is slower than copying to it: so give back what is too much little by little. For each processor two blocks more, as
    ** a region and a copy end somewhere in a block: else a small heap would give some back each time, and ask for them again. */
    static size_t kept;
    size_t needed = all_limit - blocks_used + live + 2 * processor_count + 1;
    kept -= kept / 8;
    if (kept < needed) kept = needed;
    release_memory(kept);
#ifdef GENERATIONAL
    plan_generations(new);
#endif
}


/* ---- Stopping the world ----------------------------------------------------------------- */

/*
** `running` counts the processors that may be touching the heap. To collect,
** a processor raises `stop`, sets everybody's reserve to HUGE so that their
** next space test fails, and waits until it is the only one running.
*/
#define HUGE_RESERVE  ((word)1 << 62)

static int running, stop;

/* For space: quiet code notices, too. Who wants something of P writes down what, then sets its reserve to HUGE; and P resets it, then looks what
** there is to do. An exchange, and not just a store: so whoever takes back the sign of another one also sees what that one wrote before, on
** processors that do not keep the order of stores by themselves (ARM), and nothing is forgotten. */
static void set_reserve(struct processor *P, word n)
{
    (void)__atomic_exchange_n(&P->reserve, n, __ATOMIC_ACQ_REL);
    (void)__atomic_exchange_n(&P->urgent, n, __ATOMIC_ACQ_REL);
}

/* Call with heap_lock. Until the end of the collection, if there is one, help. */
static void wait_while_stopped(void)
{
    while (stop) {
        if (!collecting || alone) { pthread_cond_wait(&resumed, &heap_lock); continue; }
        helpers++;
        pthread_mutex_unlock(&heap_lock);
        pthread_mutex_lock(&collect_lock);
        working++;
        pthread_mutex_unlock(&collect_lock);
#ifdef GENERATIONAL
        begin_work(&worker);
#endif
        work_on(&worker);
        pthread_mutex_lock(&heap_lock);
        if (--helpers == 0) pthread_cond_signal(&stopped);
        while (collecting) pthread_cond_wait(&resumed, &heap_lock);
    }
}

void begin_blocking(struct processor *P)
{
    (void)P;
    pthread_mutex_lock(&heap_lock);
    running--;
    pthread_cond_signal(&stopped);
    pthread_mutex_unlock(&heap_lock);
}

/* We may just have hidden the sign that somebody wants something of P. */
void look_again(struct processor *P)
{
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (__atomic_load_n(&P->preempt, __ATOMIC_RELAXED) || P->exhausted || signals_pending() || interruption_pending(P)) interrupt(P);
}

void end_blocking(struct processor *P)
{
    pthread_mutex_lock(&heap_lock);
    wait_while_stopped();
    running++;
    set_reserve(P, RESERVE_BYTES);
    pthread_mutex_unlock(&heap_lock);
    look_again(P);
}

void let_collect(struct processor *P)
{
    if (__atomic_load_n(&P->reserve, __ATOMIC_RELAXED) == HUGE_RESERVE) {
        begin_blocking(P);
        end_blocking(P);
    }
}

static struct { size_t collections, blocks_copied, most_blocks; word stopping, collecting, longest; } statistics;

size_t collection_count(void) { return statistics.collections; }
word collecting_ns(void) { return statistics.collecting; }
size_t heap_in_use(void) { return __atomic_load_n(&blocks_used, __ATOMIC_RELAXED) * BLOCK_BYTES; }

/* What others have in their regions is only as new as their last visit to the runtime. */
size_t bytes_allocated(word *hp)
{
    size_t words = 0;
    pthread_mutex_lock(&heap_lock);
    for (int i = 0; i < processor_count; i++) {
        struct processor *P = processors[i];
        words += P->allocated + ((P == &vm ? hp : P->hp) - P->low);
    }
    pthread_mutex_unlock(&heap_lock);
    return words * sizeof(word);
}

#ifdef TIME_PAUSES                                               /* for bench/collectors.py: each one, in processor time of the collecting thread */
static word pause_clock(void) { struct timespec t; clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return t.tv_sec * 1000000000L + t.tv_nsec; }
# define PAUSE_BEGINS()          word pause = pause_clock()
# define PAUSE_ENDS(everything)  fprintf(stderr, "pause %c %.3f ms\n", (everything) ? 'e' : 'n', (pause_clock() - pause) / 1e6)
#else
# define PAUSE_BEGINS()          ((void)0)
# define PAUSE_ENDS(everything)  ((void)0)
#endif

#ifdef GENERATIONAL
# define MEGABYTES_COPIED  (words_copied * sizeof(word) >> 20)
#else
# define MEGABYTES_COPIED  (statistics.blocks_copied * BLOCK_BYTES >> 20)
#endif
void print_statistics(void)
{
    fprintf(stderr, "collections: %zu, %.1f ms (longest %.2f ms, waiting for others to stop %.1f ms); "
            "copied %zu MB; at most %zu MB in use; %d processors; %zu pages of constants read\n",
            statistics.collections, statistics.collecting / 1e6, statistics.longest / 1e6, statistics.stopping / 1e6,
            MEGABYTES_COPIED, statistics.most_blocks * BLOCK_BYTES >> 20, processor_count, pages_read);
#ifdef GENERATIONAL
    fprintf(stderr, "generations: %zu of the collections were of everything\n", all_collections);
#endif
}

static void stop_and_collect(struct processor *P)
{
#ifdef GENERATIONAL
    everything = all_next || blocks_used > all_limit;
#endif
    word start = clock_ns(), ready;
    if (blocks_used > statistics.most_blocks) statistics.most_blocks = blocks_used;
    stop = 1;
    for (int i = 0; i < processor_count; i++) set_reserve(processors[i], HUGE_RESERVE);
    int nobody_helps = running == 1;                        /* all others sleep, or wait for something */
    while (running > 1) pthread_cond_wait(&stopped, &heap_lock);
    ready = clock_ns();
    PAUSE_BEGINS();
    collect(P, nobody_helps);
    PAUSE_ENDS(everything);
    statistics.collections++;
    statistics.blocks_copied += blocks_used - processor_count;
    statistics.stopping += ready - start;
    word all = clock_ns() - start;
    statistics.collecting += all;
    if (all > statistics.longest) statistics.longest = all;
    for (int i = 0; i < processor_count; i++) set_reserve(processors[i], RESERVE_BYTES);
    stop = 0;
    pthread_cond_broadcast(&resumed);
}

void enter_runtime(struct processor *P, size_t words)
{
    pthread_mutex_lock(&heap_lock);
    set_reserve(P, RESERVE_BYTES);
    if (stop) {                                             /* somebody else is collecting */
        running--;
        pthread_cond_signal(&stopped);
        wait_while_stopped();
        running++;
    }
    int full = blocks_used > blocks_limit;                  /* see allocate_large */
    if (full || (size_t)(P->sp - P->hp) < RESERVE + words) {
        if (full || blocks_used + 1 > blocks_limit)
            stop_and_collect(P);
        else {                                              /* go on in a new region */
            word stack = close_region(P);
            new_region(P);
            if (stack != FALSE) push_underflow(P, stack, 0);
        }
    }
    pthread_mutex_unlock(&heap_lock);
    if ((size_t)(P->sp - P->hp) < RESERVE + words) fatal("object too large for a region");
    host_release_values();
}

/* Will the collector leave this object where it is? */
int never_moves(word object)
{
    word *p = UNTAG_PTR(object, TAG_OBJECT);
    return !IN_HEAP(p) || block[BLOCK_OF(p)].use == LARGE;
}

/* May we allocate something large? If not, collect at the next space test: then ask again. */
int room_for(struct processor *P, size_t words)
{
    pthread_mutex_lock(&heap_lock);
    int ok = blocks_used + words / BLOCK_WORDS < most_alive();
#ifdef REPLAY
    ok = !REPLAYED_CHANCE('m', !ok);
    if (!ok) replay_end();
#endif
    if (!ok) blocks_limit = 0, set_reserve(P, HUGE_RESERVE);
#ifdef GENERATIONAL
    if (!ok) all_next = 1;                                  /* what is old may be garbage */
#endif
    pthread_mutex_unlock(&heap_lock);
    return ok;
}

word *allocate_large(struct processor *P, size_t words)
{
    size_t n = (words + BLOCK_WORDS - 1) / BLOCK_WORDS;
    pthread_mutex_lock(&heap_lock);
    size_t b = take_blocks(n, LARGE);
    block[b].end = (word *)words;
    P->allocated += words;
    if (blocks_used > blocks_limit) set_reserve(P, HUGE_RESERVE);   /* collect soon */
    pthread_mutex_unlock(&heap_lock);
    return BLOCK_START(b);
}

/*
** Called by each processor's OS thread when it starts. If there is a collection,
** we only wait for its end: it does not know about us yet, and may be copying
** as if it were `alone`, without atomic operations. Were we to help, there could be
** two copies of one object.
*/
void start_processor(struct processor *P)
{
    pthread_mutex_lock(&heap_lock);
    while (stop) pthread_cond_wait(&resumed, &heap_lock);
    running++;
    set_reserve(P, RESERVE_BYTES);
    new_region(P);
    pthread_attr_t usual;
    size_t c_stack = 0;                                     /* how large is it? The main one is like the others */
    if (!pthread_attr_init(&usual)) pthread_attr_getstacksize(&usual, &c_stack);
#ifdef TOWER_TRAMPOLINE
    /* each call through tower_direct_word or tower_direct_hp adds a C frame, so half as much room for the frames of direct functions */
    P->direct_bytes = (c_stack < MAX_C_STACK ? c_stack : MAX_C_STACK) / 32 & ~(size_t)7;
#else
    P->direct_bytes = (c_stack < MAX_C_STACK ? c_stack : MAX_C_STACK) / 16 & ~(size_t)7;
#endif
    P->id = processor_count;
    P->wakes = 1;
    P->random = 0x9E3779B97F4A7C15 * (P->id + 1);
    P->open_end = OPEN_END(P->id);
    processors[P->id] = P;
    __atomic_store_n(&processor_count, processor_count + 1, __ATOMIC_RELEASE);
    if (enough > may_survive()) enough = may_survive();     /* less, now that there is one more */
    if (blocks_limit > most_alive()) blocks_limit = most_alive();
#ifdef GENERATIONAL
    if (all_limit > most_alive()) all_limit = most_alive();
#endif
    pthread_mutex_unlock(&heap_lock);
}

#ifdef REPLAY
/* Has the object at p been allocated? */
int object_exists(word *p)
{
    if (!IN_HEAP(p)) return 1;
    size_t b = BLOCK_OF(p);
    return (block[b].use == SMALL && !(p >= vm.hp && p < vm.sp && p >= vm.low && p < vm.low + BLOCK_WORDS)) || block[b].use == LARGE || block[b].use == STILL;
}

size_t heap_bytes(void) { return blocks_used * BLOCK_BYTES; }

/* While a debugger looks around, objects shall stay where they are, if possible. */
void keep_objects_in_place(void) { blocks_limit += ((size_t)1 << 30) / BLOCK_BYTES; }
#endif

void interrupt(struct processor *P) { (void)__atomic_exchange_n(&P->reserve, HUGE_RESERVE, __ATOMIC_ACQ_REL); }
