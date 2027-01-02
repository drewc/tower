/*
** files.c - the file system, and other programs, for lib/files.scm
** ================================================================
**
** In an archive, and in a file of its own: programs that use none of this do not
** contain it. What can fail returns -errno, for which %error-text (system.c) has words.
*/
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
#include <sys/wait.h>
#include <unistd.h>
#include "compat.h"
#include "runtime.h"

#define FAIL(name, a, b)  TRAP(FALSE, intern(name, sizeof name - 1, &vm), a, b)
#define RESULT(call)      RETURN(FIX(REPLAYED('u', (call) < 0 ? -errno : 0)))

/* A new string with the bytes at p; there must be room for it. */
#define NEW_STRING(s, p, bytes)                                             \
    do {                                                                    \
        size_t n_ = BYTES_TO_WORDS(bytes);                                  \
        OBJECT(s, KIND_STRING, n_);                                         \
        HEADER_OF(s) = HEADER(KIND_STRING, bytes);                          \
        if (n_) OBJECT_FIELD(s, n_) = 0;                                    \
        memcpy(STRING_BYTES(s), p, bytes);                                  \
    } while (0)

/* (%set-file-times path atime mtime): the access and modification times, in microseconds since 1970 */
SEGMENT(rt_set_file_times)
{
    char path[PATH_BYTES];
    if (!IS_FIXNUM(a2) || !IS_FIXNUM(a3)) FAIL("%set-file-times", a2, a3);
    int error = c_path(a1, path);
    if (error) RETURN(FIX(error));
    sword at = UNFIX(a2), mt = UNFIX(a3);
    struct timespec t[2] = { { (time_t)(at / 1000000), (long)((at % 1000000) * 1000) },
                             { (time_t)(mt / 1000000), (long)((mt % 1000000) * 1000) } };
    if (t[0].tv_nsec < 0) { t[0].tv_sec -= 1; t[0].tv_nsec += 1000000000; }
    if (t[1].tv_nsec < 0) { t[1].tv_sec -= 1; t[1].tv_nsec += 1000000000; }
    RESULT(utimensat(AT_FDCWD, path, t, 0));
}

/* (%change-files what path to): 0 delete the file, 1 or the empty directory; 2 make a directory; 3 rename */
SEGMENT(rt_change_files)
{
    char path[PATH_BYTES], to[PATH_BYTES];
    if (!IS_FIXNUM(a1)) FAIL("%change-files", a1, a2);
    int error = c_path(a2, path);
    if (error) RETURN(FIX(error));
    switch (UNFIX(a1)) {
    case 0: RESULT(unlink(path));
    case 1: RESULT(rmdir(path));
    case 2: RESULT(mkdir(path, 0777));
    default:
        error = c_path(a3, to);
        if (error) RETURN(FIX(error));
        RESULT(rename(path, to));
    }
}

/* what: 0 type (S_IFMT), 1 mode, 2 size, 3 mtime seconds, 4 mtime nanoseconds, 5 device, 6 inode, 7 links,
** 8 owner, 9 group, 10 atime seconds, 11 ctime seconds */
static sword file_status(const char *path, word follow, word what)
{
    struct stat s;
    if ((follow == FIX(0) ? lstat(path, &s) : stat(path, &s)) < 0) return -errno;
    switch (UNFIX(what)) {
    case 0: return s.st_mode & S_IFMT;
    case 1: return s.st_mode & 07777;
    case 2: return s.st_size;
    case 3: return (sword)s.st_mtim.tv_sec;
    case 4: return (sword)s.st_mtim.tv_nsec;
    case 5: return (sword)s.st_dev;
    case 6: return (sword)s.st_ino;
    case 7: return (sword)s.st_nlink;
    case 8: return (sword)s.st_uid;
    case 9: return (sword)s.st_gid;
    case 10: return (sword)s.st_atim.tv_sec;
    case 11: return (sword)s.st_ctim.tv_sec;
    default: return 0;
    }
}

/* (%file-status path what follow): 1 to follow a symbolic link; what as in file_status */
SEGMENT(rt_file_status)
{
    char path[PATH_BYTES];
    if (!IS_FIXNUM(a2) || !IS_FIXNUM(a3)) FAIL("%file-status", a2, a3);
    int error = c_path(a1, path);
    if (error) RETURN(FIX(error));
    RETURN(FIX(REPLAYED('s', file_status(path, a3, a2))));
}

static sword open_directory(const char *path)
{
    DIR *d = opendir(path);
    return d ? (sword)(uintptr_t)d : -errno;
}

/* (%open-directory path): something for %next-entry */
SEGMENT(rt_open_directory)
{
    char path[PATH_BYTES];
    int error = c_path(a1, path);
    if (error) RETURN(FIX(error));
    RETURN(FIX(REPLAYED('d', open_directory(path))));
}

/* The length of the next name, which goes to `name`; at the end, 0 or an error. */
static sword next_entry(DIR *d, char name[NAME_MAX + 1])
{
    errno = 0;
    struct dirent *e = readdir(d);
    if (!e) {
        int error = errno;
        closedir(d);
        return -error;
    }
    size_t n = strnlen(e->d_name, NAME_MAX);
    memcpy(name, e->d_name, n);
    return n;
}

/* (%next-entry directory): a name; or how reading ended, 0 or an error, and then it is closed */
SEGMENT(rt_next_entry)
{
    POLL_MORE(rt_next_entry, 1, 2 + BYTES_TO_WORDS(NAME_MAX + 1));
    char name[NAME_MAX + 1];
    sword n = REPLAYED_BYTES('n', name, next_entry((DIR *)(uintptr_t)UNFIX(a1), name));
    if (n <= 0) RETURN(FIX(n));
    word s;
    NEW_STRING(s, name, n);
    RETURN(s);
}

/* (%real-path path): absolute, without symbolic links */
SEGMENT(rt_real_path)
{
    POLL_MORE(rt_real_path, 1, 2 + BYTES_TO_WORDS(PATH_MAX));
    char path[PATH_BYTES], real[PATH_MAX];
    int error = c_path(a1, path);
    if (error) RETURN(FIX(error));
#ifndef __linux__
    if (!strcmp(path, "/proc/self/exe") && own_executable(path, sizeof path)) RETURN(FIX(-ENOENT));
#endif
    sword n = REPLAYED_BYTES('p', real, realpath(path, real) ? (sword)strlen(real) : -errno);
    if (n <= 0) RETURN(FIX(n));
    word s;
    NEW_STRING(s, real, n);
    RETURN(s);
}

/* (%javascript request buffers): only the target WebAssembly has it */
SEGMENT(rt_javascript)
{
    RETURN(FIX(-ENOSYS));
}

/* Returns the process, or an error. fd: see `ended` and `output` below. */
static sword start_program(char **words, int output, int fd[2])
{
    extern char **environ;
    int ends[2] = { -1, -1 };
    if (output && pipe2(ends, O_CLOEXEC) < 0) return -errno;

    /* What we do about signals is not for others. */
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    sigset_t none, usual;
    sigemptyset(&none);
    sigemptyset(&usual);
    sigaddset(&usual, SIGINT);
    sigaddset(&usual, SIGPROF);
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setsigdefault(&attributes, &usual);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    posix_spawn_file_actions_init(&actions);
    if (ends[1] >= 0) posix_spawn_file_actions_adddup2(&actions, ends[1], 1);

    pid_t process;
    int error = posix_spawnp(&process, words[0], &actions, &attributes, words, environ);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    if (ends[1] >= 0) close(ends[1]);
    if (error) {
        if (ends[0] >= 0) close(ends[0]);
        return -error;
    }
#ifdef __linux__
    fd[0] = syscall(SYS_pidfd_open, process, 0);
#else
    fd[0] = process_descriptor(process);
#endif
    fd[1] = ends[0];
    return process;
}

/* (%start-program words output?): run the program (car words), looked up in PATH, without a
** shell. Its output goes where ours goes; or with output?, into a pipe. Returns an error, or a list
** (process ended output): the last two are file descriptors, or -1 if there is none. Something can
** be read from `ended` when the process has ended, for threads that wait. */
SEGMENT(rt_start_program)
{
    POLL(rt_start_program, 2);
    size_t count = 0, bytes = 0;
    word l;
    for (l = a1; IS_PAIR(l); l = CDR(l)) {
        if (!IS_STRING(CAR(l))) break;
        count++;
        bytes += STRING_LENGTH(CAR(l)) + 1;
    }
    if (l != NIL || count == 0) FAIL("%start-program", a1, a2);

    /* The pointers, then the bytes they point to */
    char **words = malloc((count + 1) * sizeof(char *) + bytes);
    if (!words) RETURN(FIX(-ENOMEM));
    char *p = (char *)(words + count + 1);
    count = 0;
    for (l = a1; IS_PAIR(l); l = CDR(l)) {
        size_t n = STRING_LENGTH(CAR(l));
        if (memchr(STRING_BYTES(CAR(l)), 0, n)) { free(words); RETURN(FIX(-EINVAL)); }
        words[count++] = p;
        memcpy(p, STRING_BYTES(CAR(l)), n);
        p[n] = 0;
        p += n + 1;
    }
    words[count] = NULL;

    int fd[2] = { -1, -1 };
    sword process = REPLAYED('g', start_program(words, a2 != FALSE, fd));
    free(words);
    if (process < 0) RETURN(FIX(process));
    sword ended = REPLAYED('g', fd[0]), output = REPLAYED('g', fd[1]);
    word result;
    CONS(result, FIX(output), NIL);
    CONS(result, FIX(ended), result);
    CONS(result, FIX(process), result);
    RETURN(result);
}

static sword wait_for(pid_t process)
{
    int status = 0;
    pid_t ended;
    do ended = waitpid(process, &status, 0); while (ended < 0 && errno == EINTR);
    return ended < 0 ? -errno : WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
}

/* (%wait-for-program process): its exit status, or like the shell, 128 + the signal that ended it */
SEGMENT(rt_wait_for_program)
{
    if (!IS_FIXNUM(a1)) FAIL("%wait-for-program", a1, FALSE);
    pid_t process = (pid_t)UNFIX(a1);
    SAVE_REGISTERS();
    begin_blocking(&vm);
    sword status = REPLAYED('G', wait_for(process));
    end_blocking(&vm);
    LOAD_REGISTERS();
    RETURN(FIX(status));
}

