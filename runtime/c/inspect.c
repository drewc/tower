/*
** inspect.c - for debuggers: what is in a closure, in a stack
** ===========================================================
**
** The compiler writes a table (tower_code) that says for each segment which
** procedure it belongs to and, if calls return to it, the names of the
** variables found in the frame. This costs nothing when programs run.
** lib/debug.scm makes backtraces and descriptions from it.
*/
#include "runtime.h"

static const struct code_info *search_code(word code)
{
    for (const struct code_info *c = __start_tower_code; c < __stop_tower_code; c++)
        if (CODE(c->code) == code) return c;
    return find_module_code(code);
}

/* The tables are long, but debuggers and profilers ask for the same few. */
#ifndef REPLAY
static
#endif
const struct code_info *find_code(word code)
{
    static _Thread_local struct { word code; const struct code_info *info; } found[256];
    size_t i = (code >> 4) % 256;
    if (found[i].code != code || !found[i].info) found[i].code = code, found[i].info = search_code(code);
    return found[i].info;
}

/* The value of a captured variable. If it is assigned, it is in a cell: people do not want to see that. */
static word value_of(word w)
{
    return IS_CELL(w) ? CELL_VALUE(w) : w;
}

/*
** (%closure-parts f): #(info variable ...), the values of the variables that the
** procedure f has captured. info is #(name parameters captured position source),
** or for a continuation the symbol `continuation`, or #f if nothing is known.
*/
SEGMENT(rt_closure_parts)
{
    if (!IS_CLOSURE(a1)) TRAP(FALSE, intern("%closure-parts", 14, &vm), a1, FALSE);
    int clauses = COUNT_OF(a1) >= 3 && CLOSURE_VAR(a1, 0) == CLAUSES ? 2 : 0;
    size_t n = COUNT_OF(a1) - clauses;
    POLL_MORE(rt_closure_parts, 1, n + 1);
    word parts = TAG_PTR(hp, TAG_OBJECT);
    hp += n + 1;
    const struct code_info *c = find_code((clauses ? CLOSURE_VAR(a1, 1) : CLOSURE_CODE(a1)) + TAG_CODE);
    HEADER_OF(parts) = HEADER(KIND_VECTOR, n);
    VECTOR_REF(parts, 0) = c ? c->info : CLOSURE_CODE(a1) == ENTRY(rt_continue) ? intern("continuation", 12, &vm) : FALSE;
    for (size_t i = 1; i < n; i++) VECTOR_REF(parts, i) = value_of(CLOSURE_VAR(a1, i - 1 + clauses));
    RETURN(parts);
}

/*
** (%stack-frame k i): the frame at word i of the continuation object k, as
** #(info names next k cuts self value ...), where next is the place of the next frame, in the
** object k; or #f at the end. Where the runtime has cut the stack is no business of
** programs: this goes on behind an underflow frame, in another object, and only counts
** them (cuts, for tests). If callers had to do that, a replay would take
** another time, as its stack may be cut elsewhere. A segment that was
** interrupted at its start, or in a loop, and is to start again, appears with its
** variables like the others (see rt_retry); self is then its procedure, if that has captured variables, and else #f. Other frames of the runtime have #f
** as info, except where a primitive failed: that is the procedure, or what %blame!
** said; and where NOTE_CALLER left a note: that is what it says, and `names` is #f; and the mark of an exit
** says who made that in a tail call.
*/
SEGMENT(rt_stack_frame)
{
    word *image = STACK_IMAGE(a1), k = a1;
    size_t i = UNFIX(a2), end = IMAGE_WORDS(k), cuts = 0;
    for (; i < end && image[i] == CODE(rt_underflow); cuts++) {
        k = image[i + 1], i = UNFIX(image[i + 2]);
        image = STACK_IMAGE(k), end = IMAGE_WORDS(k);
    }
    if (i >= end) RETURN(FALSE);
    size_t next = i + 1;
    word code = image[i], *values = image + i + 1;
    if (code == CODE(rt_restart)) code = CODE((segment)(uintptr_t)image[i + 1]), values = image + i + 4;
    const struct code_info *c = find_code(code);
    if (values != image + i + 1) {
        next = i + restart_words(image + i, image + end);
        if (c && IS_PAIR(c->saved) && !IS_SYMBOL(CAR(c->saved)) && image[i + 3] != NOTHING) values--;   /* the first is in the closure: see live.scm */
    }
    else if (c) for (word l = c->saved; IS_PAIR(l); l = CDR(l)) next++;
    else while (next < end && TAG_OF(image[next]) != TAG_CODE) next++;
    size_t skipped = values - (image + i), n = next - i - skipped + 6;
    POLL_MORE(rt_stack_frame, 2, n + 1);                    /* only then we keep what we have computed */
    word frame = TAG_PTR(hp, TAG_OBJECT);
    hp += n + 1;
    HEADER_OF(frame) = HEADER(KIND_VECTOR, n);
    VECTOR_REF(frame, 0) = c ? c->info : code == CODE(rt_after_trap) || code == CODE(rt_note) ? image[i + 1]
                         : code == CODE(rt_mark) ? EXIT_PLACE(image[i + 1]) : FALSE;
    VECTOR_REF(frame, 1) = c ? c->saved : code == CODE(rt_note) ? FALSE : NIL;
    VECTOR_REF(frame, 2) = FIX(next);
    VECTOR_REF(frame, 3) = k;
    VECTOR_REF(frame, 4) = FIX(cuts);
    VECTOR_REF(frame, 5) = skipped > 1 && IS_CLOSURE(image[i + 3]) ? image[i + 3] : FALSE;
    for (size_t j = 6; j < n; j++) VECTOR_REF(frame, j) = value_of(values[j - 6]);
    RETURN(frame);
}

