#!/usr/bin/env python3
"""Run a program that may do anything, without harm to the machine.

    limited.py SECONDS MEGABYTES command...

Stops the command and what it started when it takes more time or memory than
that, or prints more than 1 MB (also from the shell, for tests that are not
random: they can go wrong as well).

Limits of the system on address space or data are of no use here: they count
the 64 GB that our runtime reserves and does not touch. So we look at the memory
that is really used, twenty times a second.
"""
import ctypes, os, resource, selectors, signal, subprocess, sys, time

OUTPUT = 1 << 20
PAGE = os.sysconf('SC_PAGE_SIZE')
libc = ctypes.CDLL(None)
running = set()                                 # processes; each leads a group


def tree(pid):
    """The process and all below it."""
    yield pid
    try:
        for thread in os.listdir(f'/proc/{pid}/task'):
            with open(f'/proc/{pid}/task/{thread}/children') as f:
                for child in f.read().split():
                    yield from tree(int(child))
    except OSError:                             # it has ended meanwhile
        pass


def memory(pid):
    total = 0
    for p in tree(pid):
        try:
            with open(f'/proc/{p}/statm') as f:
                total += int(f.read().split()[1]) * PAGE
        except (OSError, IndexError):
            pass
    return total


def stop(pid):
    """Stop the process, what is below it, and what is left of its group."""
    for p in list(tree(pid)):
        try:
            os.kill(p, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        os.killpg(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def stop_all(signal_number, frame):
    """Handler of signals: when we are stopped, so is all that we started."""
    for pid in list(running):
        stop(pid)
    os._exit(128 + signal_number)


def stop_all_on_signals():
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(s, stop_all)


def prepare():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if hasattr(libc, 'prctl'):                  # only Linux has it
        libc.prctl(1, signal.SIGKILL)           # PR_SET_PDEATHSIG: do not outlive us


def run(command, seconds, megabytes, input=b'', env=None, output=OUTPUT):
    """Returns (status, out, err). status: the exit status, or 'timeout', 'too much
    memory' or 'too much output'; out and err: what it had printed until then."""
    p = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         env=env, start_new_session=True, preexec_fn=prepare)
    running.add(p.pid)
    texts = {p.stdout: bytearray(), p.stderr: bytearray()}
    stopped, end = None, time.monotonic() + seconds
    try:
        try:
            p.stdin.write(input)                # must fit in a pipe: 64 KB
            p.stdin.close()
        except BrokenPipeError:
            pass
        with selectors.DefaultSelector() as selector:
            for f in texts:
                selector.register(f, selectors.EVENT_READ)
            check = 0
            while selector.get_map() and not stopped:
                for key, _ in selector.select(.05):
                    data = os.read(key.fd, 1 << 16)
                    texts[key.fileobj] += data
                    if not data:
                        selector.unregister(key.fileobj)
                    if len(texts[key.fileobj]) > output:
                        stopped = 'too much output'
                now = time.monotonic()
                if now > check:
                    check = now + .05
                    if now > end:
                        stopped = 'timeout'
                    elif memory(p.pid) > megabytes << 20:
                        stopped = 'too much memory'
            while not stopped and p.poll() is None:     # it has closed its output, but goes on
                time.sleep(.01)
                if time.monotonic() > end:
                    stopped = 'timeout'
                elif memory(p.pid) > megabytes << 20:
                    stopped = 'too much memory'
    finally:
        stop(p.pid)
        running.discard(p.pid)
        p.wait()
        for f in (p.stdin, p.stdout, p.stderr):
            try:
                f.close()
            except BrokenPipeError:
                pass
    return stopped or p.returncode, bytes(texts[p.stdout][:output]), bytes(texts[p.stderr][:output])


if __name__ == '__main__':
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    stop_all_on_signals()
    status, out, err = run(sys.argv[3:], float(sys.argv[1]), int(sys.argv[2]))
    sys.stdout.buffer.write(out)
    sys.stdout.flush()
    sys.stderr.buffer.write(err)
    if isinstance(status, str):
        print(f'\nstopped: {status}: {" ".join(sys.argv[3:])}', file=sys.stderr)
        status = 124
    sys.exit(status if status >= 0 else 128 - status)
