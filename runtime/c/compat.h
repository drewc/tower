/*
** compat.h - what is Linux's, on FreeBSD and macOS
** ==================================================
**
** The runtime is written for Linux. Elsewhere, this says the few things that it
** uses in other words: the little of epoll that poll.c needs, by kqueue; the
** descriptor that becomes readable when a process ends; and some names. It is
** included after the headers of the system.
*/
#ifndef TOWER_COMPAT_H
#define TOWER_COMPAT_H

#if defined(__FreeBSD__) || defined(__APPLE__)
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <sys/types.h>
#include <sys/event.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#undef  MAP_NORESERVE           /* memory is only taken when it is touched anyway */
#define MAP_NORESERVE 0
#undef  MAP_STACK               /* on FreeBSD it means a stack that grows, with rules of its own */
#define MAP_STACK 0
#ifndef CLOCK_MONOTONIC_COARSE
# ifdef CLOCK_MONOTONIC_FAST
#  define CLOCK_MONOTONIC_COARSE CLOCK_MONOTONIC_FAST
# else
#  define CLOCK_MONOTONIC_COARSE CLOCK_MONOTONIC
# endif
#endif

/* ---- epoll, as much as poll.c uses: EPOLLIN and EPOLLOUT, once with EPOLLONESHOT ------------------------- */

#define EPOLLIN         POLLIN
#define EPOLLOUT        POLLOUT
#define EPOLLERR        POLLERR
#define EPOLLHUP        POLLHUP
#define EPOLLONESHOT    (1u << 30)
#define EPOLL_CTL_ADD   1
#define EPOLL_CTL_MOD   3
#define EPOLL_CLOEXEC   O_CLOEXEC

struct epoll_event { uint32_t events; union { int fd; } data; };

static inline int epoll_create1(int flags)
{
    int q = kqueue();
    if (q >= 0 && flags) fcntl(q, F_SETFD, FD_CLOEXEC);
    return q;
}

static inline int epoll_ctl(int q, int operation, int fd, struct epoll_event *e)
{
    struct stat s;
    if (fstat(fd, &s)) return -1;
    if (S_ISREG(s.st_mode) || S_ISDIR(s.st_mode)) return errno = EPERM, -1;   /* never makes anybody wait */
    unsigned short once = e->events & EPOLLONESHOT ? EV_ONESHOT : 0;
    struct kevent change;
    const struct { uint32_t event; short filter; } both[] = { { EPOLLIN, EVFILT_READ }, { EPOLLOUT, EVFILT_WRITE } };
    for (int i = 0; i < 2; i++) {
        int wanted = (e->events & both[i].event) != 0;
        if (!wanted && operation == EPOLL_CTL_ADD) continue;
        EV_SET(&change, fd, both[i].filter, wanted ? EV_ADD | EV_ENABLE | once : EV_DELETE, 0, 0, 0);
        if (kevent(q, &change, 1, NULL, 0, NULL) && wanted) return -1;        /* to delete what is not there is no error */
    }
    return 0;
}

static inline int epoll_wait(int q, struct epoll_event *events, int most, int milliseconds)
{
    struct kevent happened[64];
    struct timespec t = { milliseconds / 1000, (milliseconds % 1000) * 1000000L };
    int n = kevent(q, NULL, 0, happened, most < 64 ? most : 64, milliseconds < 0 ? NULL : &t);
    for (int i = 0; i < n; i++) {
        events[i].data.fd = (int)happened[i].ident;
        events[i].events = happened[i].filter == EVFILT_WRITE ? EPOLLOUT : EPOLLIN;
        if (happened[i].flags & EV_EOF) events[i].events |= EPOLLHUP;
    }
    return n;
}

/* A descriptor that is readable when the process has ended, or -1. */
static inline int process_descriptor(pid_t process)
{
    int q = epoll_create1(EPOLL_CLOEXEC);
    struct kevent change;
    EV_SET(&change, process, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, 0);
    if (q >= 0 && kevent(q, &change, 1, NULL, 0, NULL)) { close(q); q = -1; }
    return q;
}

/* The file of this program, as Linux says it in /proc/self/exe. */
#ifdef __APPLE__
#include <mach-o/dyld.h>
static inline int own_executable(char *path, size_t size)
{
    uint32_t n = (uint32_t)size;
    return _NSGetExecutablePath(path, &n) ? -1 : 0;
}
#else
#include <sys/sysctl.h>
static inline int own_executable(char *path, size_t size)
{
    int name[] = { CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1 };
    return sysctl(name, 4, path, &size, NULL, 0);
}
#endif
#endif

/* ---- What Linux shows of a process in files, each string ended by a zero byte -------------------------------- */

#ifndef __linux__
#include <stdio.h>
#include <string.h>
/* As open, but /proc/self/cmdline and environ (lib/files.scm, lib/r7rs/system.scm) are made when they are opened. */
static inline int open_or_proc(const char *path, int flags, int mode, char **arguments)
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
# define open_or_proc(path, flags, mode, arguments) open(path, flags, mode)
#endif

/* ---- Two ends of a signal that can be polled: writing 8 bytes to [1] makes [0] readable ------------------ */

#ifdef __APPLE__
static inline int event_pair(int end[2])
{
    if (pipe(end)) return -1;
    for (int i = 0; i < 2; i++) {
        fcntl(end[i], F_SETFD, FD_CLOEXEC);
        fcntl(end[i], F_SETFL, O_NONBLOCK);
    }
    return 0;
}

static inline int ppoll(struct pollfd *p, nfds_t n, const struct timespec *t, const void *mask)
{
    (void)mask;
    return poll(p, n, !t ? -1 : t->tv_sec >= 1000000 ? 1000000000 : (int)(t->tv_sec * 1000 + (t->tv_nsec + 999999) / 1000000));
}

static inline int pipe2(int end[2], int flags)
{
    (void)flags;                /* only O_CLOEXEC is asked for */
    if (pipe(end)) return -1;
    fcntl(end[0], F_SETFD, FD_CLOEXEC);
    fcntl(end[1], F_SETFD, FD_CLOEXEC);
    return 0;
}
#else
#include <sys/eventfd.h>
static inline int event_pair(int end[2])
{
    end[0] = end[1] = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    return end[0] < 0 ? -1 : 0;
}
#endif

#endif
