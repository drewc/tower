/*
** poll.c - threads waiting for files, pipes, sockets, terminals
** =============================================================
**
** A green thread that reads from a pipe should not stop the processor it runs
** on. So before reading, lib/input.scm asks for the file descriptor to be
** ready:
**
**     (%wait-for-fd fd write? thread until)
**
** adds the suspended thread to those waiting for fd, and returns #t; or returns
** #f if there is no need to wait: fd is ready, is a file on disk, or is not
** valid, in which case the operation itself will say so. `write?` may also be 0 for #f and 1 for #t: whoever asks has just tried
** the operation, and it would have had to wait. If `until` is not #f, the
** thread is also a sleeper, until then. Whoever wakes it takes it out of both places.
**
** The operating system (epoll) knows which descriptors are ready. Processors that have
** nothing else to do ask it: see "Finding something to do" in scheduler.c, whose
** idle_lock protects everything here.
*/
#define _GNU_SOURCE
#include "runtime.h"
#include <errno.h>
#include <poll.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <unistd.h>

/* All threads waiting for one descriptor form a list, linked by index. */
static struct waiter { word thread; int next; short events; } *waiters;
static int waiter_count, waiter_size, free_waiters = -1;    /* free_waiters: list of unused ones */
static struct file {                                    /* files[fd] */
    int first;                                          /* its list, or -1 */
    short closing;                                      /* how many are just closing it: see poll_close */
    short watched;                                      /* does epoll know it? If C has closed it, that is not so any more */
} *files;
static int file_count;
static int waiting;                                     /* number of threads */
static int epoll = -1, alarm_fd, tick_fd;               /* alarm_fd: ready if poll_files shall return; tick_fd: if tick_wait shall */

#ifdef REPLAY                                           /* the processor itself asks: ask_files */
# define EPOLL 0
#else
# define EPOLL 1
#endif

int threads_poll(void) { return __atomic_load_n(&waiting, __ATOMIC_RELAXED); }

static void *grow(void *p, int *size, int wanted, size_t each)
{
    while (*size < wanted) *size = 2 * *size + 64;
    p = realloc(p, *size * each);
    if (!p) fatal("out of memory");
    return p;
}

static void know_file(int fd)
{
    if (fd < file_count) return;
    int old = file_count;
    files = grow(files, &file_count, fd + 1, sizeof *files);
    for (int i = old; i < file_count; i++) files[i] = (struct file){ .first = -1 };
}

/* Tell the system what the threads in the list of fd wait for. False if it is a
** descriptor that never makes anybody wait. */
static int watch(int fd)
{
    struct epoll_event e = { .events = EPOLLONESHOT, .data.fd = fd };
    for (int i = files[fd].first; i >= 0; i = waiters[i].next) e.events |= waiters[i].events;
    int guess = files[fd].watched ? EPOLL_CTL_MOD : EPOLL_CTL_ADD, other = files[fd].watched ? EPOLL_CTL_ADD : EPOLL_CTL_MOD;
    return files[fd].watched = epoll_ctl(epoll, guess, fd, &e) == 0
                               || ((errno == ENOENT || errno == EEXIST) && epoll_ctl(epoll, other, fd, &e) == 0);
}

/* Take the waiter *link out of its list. */
static void remove_waiter(int *link)
{
    int i = *link;
    *link = waiters[i].next;
    waiters[i] = (struct waiter){ FALSE, free_waiters, 0 };
    free_waiters = i;
    __atomic_store_n(&waiting, waiting - 1, __ATOMIC_RELAXED);
}

/* Make ready the threads waiting for one of these events on fd. */
static void wake_waiters(int fd, unsigned events)
{
    if (events & (EPOLLERR | EPOLLHUP)) events |= EPOLLIN | EPOLLOUT;
    for (int *link = &files[fd].first; *link >= 0; ) {
        struct waiter *w = &waiters[*link];
        if (w->events & events) {
            word thread = w->thread;
            remove_waiter(link);
            cancel_sleep(thread);
            make_ready(thread);
        } else
            link = &w->next;
    }
}

#ifdef REPLAY
/* The same without another OS thread, where replay.c asks for it. */
int ask_files(int wait, word until)
{
    static struct pollfd *p;
    static int size;
    int n = 0, ready;
    if (!waiting && !wait) return 0;
    if (replay_playing()) {
        if (wait ? (ready = (int)replay_get('I')) < 0 : !replay_optional('P', 0)) return -1;
        if (!wait) ready = (int)replay_more(0);
        for (int i = 0; i < ready; i++) {
            int fd = (int)replay_more(0);
            wake_waiters(fd, (unsigned)replay_more(0));
        }
        replay_end();
        return ready;
    }
    for (int fd = 0; fd < file_count; fd++) {
        if (files[fd].first < 0) continue;
        if (n == size) p = grow(p, &size, n + 1, sizeof *p);
        p[n] = (struct pollfd){ .fd = fd };
        for (int i = files[fd].first; i >= 0; i = waiters[i].next) p[n].events |= waiters[i].events;
        n++;
    }
    struct timespec t = { 0 };
    word now = clock_ns();
    if (until > now) t = (struct timespec){ (until - now) / 1000000000, (until - now) % 1000000000 };
    ready = ppoll(p, n, wait && !until ? NULL : &t, NULL);
    if (ready < 0 && errno != EINTR) fatal("poll failed");
    if (wait) replay_put('I', ready);
    else if (!replay_optional('P', ready > 0)) return 0;
    else replay_more(ready);
    if (ready < 0) return -1;
    for (int i = 0; i < n; i++)
        if (p[i].revents) {
            replay_more(p[i].fd);
            replay_more(p[i].revents);
            wake_waiters(p[i].fd, p[i].revents);
        }
    return ready;
}
#endif

/* Is what the thread waits for there? */
int file_ready(int fd, word thread)
{
    for (int i = EPOLL ? files[fd].first : -1; i >= 0; i = waiters[i].next)      /* a replay must not ask: when it wakes whom is in the log */
        if (waiters[i].thread == thread) return poll(&(struct pollfd){ .fd = fd, .events = waiters[i].events }, 1, 0) != 0;
    return 0;
}

int stop_waiting(int fd, word thread)
{
    if (fd < 0 || fd >= file_count) return 0;
    for (int *link = &files[fd].first; *link >= 0; link = &waiters[*link].next)
        if (waiters[*link].thread == thread) return remove_waiter(link), 1;
    return 0;
}

/* Called once, by start_scheduler. */
void start_polling(void)
{
    epoll = epoll_create1(EPOLL_CLOEXEC);
    alarm_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    tick_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    struct epoll_event e = { .events = EPOLLIN, .data.fd = alarm_fd };
    if (epoll < 0 || alarm_fd < 0 || tick_fd < 0 || epoll_ctl(epoll, EPOLL_CTL_ADD, alarm_fd, &e)) fatal("cannot wait for files");
}

#if defined(__GLIBC__)
# if __GLIBC_PREREQ(2, 35)
#  define HAVE_EPOLL_PWAIT2
# endif
#endif
static _Thread_local struct epoll_event ready[64];      /* what the system has told this processor */

static int poll_for(const struct timespec *time)
{
#ifdef HAVE_EPOLL_PWAIT2
    int n = epoll_pwait2(epoll, ready, 64, time, NULL);
    if (n < 0 && errno == ENOSYS)                       /* a kernel before 5.11 */
#else
    int n;                                              /* an older C library, or another: to the millisecond, rounded up */
#endif
    n = epoll_wait(epoll, ready, 64, !time ? -1 : time->tv_sec >= 1000000 ? 1000000000 : (int)(time->tv_sec * 1000 + (time->tv_nsec + 999999) / 1000000));
    if (n < 0 && errno != EINTR) fatal("epoll_wait failed");
    return n < 0 ? 0 : n;
}

/* This can take long, so the collector must not wait for us, and we do not touch any
** thread. That is for poll_wake, afterwards. */
int poll_files(word until)
{
    if (until == ~(word)0) return poll_for(NULL);
    word now = clock_ns(), left = until > now ? until - now : 0;
    return poll_for(&(struct timespec){ left / 1000000000, left % 1000000000 });
}

void poll_wake(int n)
{
    lock_scheduler();
    for (int i = 0; i < n; i++) {
        int fd = ready[i].data.fd;
        if (fd == alarm_fd) continue;
        wake_waiters(fd, ready[i].events);
        if (files[fd].first >= 0) watch(fd);
    }
    unlock_scheduler();
    if (n > 1) wake_somebody();                         /* the first is for us */
}

void poll_now(void)
{
    int n = threads_poll() ? poll_for(&(struct timespec){ 0, 0 }) : 0;
    if (n) poll_wake(n);
}

/* Only the scheduler's watchman waits, so only it turns the alarm off, holding the lock. */
void poll_alarm(int on)
{
    uint64_t n = 1;
    ssize_t r = on ? write(alarm_fd, &n, sizeof n) : read(alarm_fd, &n, sizeof n);
    (void)r;
}

/* For the ticker: wait until a time, until somebody calls wake_ticker, or if `files`, until some are ready. Are there any? They
** remain so: poll_now of a processor will find them. */
int tick_wait(word until, int files)
{
    struct pollfd p[2] = { { .fd = tick_fd, .events = POLLIN }, { .fd = epoll, .events = POLLIN } };
    word now = clock_ns(), left = until > now ? until - now : 0;
    uint64_t n;
    int ready = ppoll(p, files ? 2 : 1, &(struct timespec){ left / 1000000000, left % 1000000000 }, NULL);
    if (ready > 0 && p[0].revents) (void)!read(tick_fd, &n, sizeof n);
    return ready > 0 && files && p[1].revents;
}
void wake_ticker(void)
{
    uint64_t n = 1;
    (void)!write(tick_fd, &n, sizeof n);
}

/*
** Close fd. Whoever waits for it will find out when trying: so we close it before
** waking them, or they could try too soon, and wait again.
**
** To close a socket can take the system longer than all the rest of a turn, as it sends a packet; so that nobody
** else has to wait for it, we do not hold the lock then, unless somebody waits for fd, which is rare. Who begins to wait
** meanwhile cannot tell the system: `closing` says so. When fd is closed, we do it for them. If that fails, fd
** is not valid, and they are woken; else the number already belongs to another file, and it is that file they wait for.
*/
int poll_close(int fd)
{
    if (EPOLL && epoll < 0) return close(fd);           /* there is only one thread */
    lock_scheduler();
    if (fd >= 0 && fd < file_count + 4096) know_file(fd);   /* the system takes the lowest number: this one is wrong, or an exception */
    int known = fd >= 0 && fd < file_count, unlock = known && files[fd].first < 0;
    if (known) files[fd].watched = 0;
    if (unlock) files[fd].closing++, unlock_scheduler();
    int r = REPLAYED('x', close(fd));
    if (unlock) lock_scheduler(), files[fd].closing--;
    int wake = known && files[fd].first >= 0 && !(unlock && (files[fd].closing || (EPOLL && watch(fd))));
    if (wake) wake_waiters(fd, EPOLLIN | EPOLLOUT);
    unlock_scheduler();
    if (wake) wake_somebody();
    return r;
}

/* For the collector. */
void visit_waiters(void (*visit)(word *))
{
    for (int i = 0; i < waiter_count; i++) visit(&waiters[i].thread);
}

SEGMENT(rt_wait_for_fd)
{
    if (!IS_FIXNUM(a1)) TRAP(FALSE, intern("%wait-for-fd", 12, &vm), a1, a2);
    int fd = (int)UNFIX(a1);
    word until = MORE(4);
    short events = a2 == FALSE || a2 == FIX(0) ? POLLIN : POLLOUT;      /* the same numbers as EPOLLIN and EPOLLOUT */
    struct pollfd p = { .fd = fd, .events = events };
    int tried = EPOLL && IS_FIXNUM(a2);                 /* then we need not ask first; if it is ready by now, epoll says so soon */
    if (REPLAYED('f', fd < 0 || (!tried && poll(&p, 1, 0) != 0))) RETURN(FALSE);

    start_scheduler();
    lock_scheduler();
    know_file(fd);
    int i = free_waiters;
    if (i >= 0) free_waiters = waiters[i].next;
    else {
        if (waiter_count == waiter_size) waiters = grow(waiters, &waiter_size, waiter_count + 1, sizeof *waiters);
        i = waiter_count++;
    }
    waiters[i] = (struct waiter){ a3, files[fd].first, events };
    files[fd].first = i;
    __atomic_store_n(&waiting, waiting + 1, __ATOMIC_RELAXED);
    int watched = EPOLL && !files[fd].closing ? watch(fd) : 1;
    if (!watched) remove_waiter(&files[fd].first);
    else if (until != FALSE) sleep_until(UNFIX(until), a3, fd);
    unlock_scheduler();
    RETURN(watched ? TRUE : FALSE);
}

/* (%cancel-wait-for-fd fd thread): if it is still waiting, nobody will wake it. Was it? */
SEGMENT(rt_cancel_wait_for_fd)
{
    lock_scheduler();
    int found = stop_waiting((int)UNFIX(a1), a2);
    if (found) cancel_sleep(a2);
    unlock_scheduler();
    RETURN(BOOL(found));
}

