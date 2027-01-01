#!/usr/bin/env python3
# What stays in TMPDIR, next to the program and in build/ when a build fails or is ended? Nothing.
#
#     leftovers.py
#
# The C compiler fails, is killed, fails for one of several parts, or cannot write any more; control-C, SIGTERM or SIGHUP
# come while it runs, or while our compiler writes the C.
import glob, os, resource, shutil, signal, subprocess, sys, tempfile, time
os.environ['TOWER_LANGUAGE'] = 'core'      # of files without imports

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
tower = root + '/bin/tower'
top = tempfile.mkdtemp()
here, scratch = top + '/here', top + '/scratch'
os.mkdir(here); os.mkdir(scratch)
wrong = number = 0

def write(name, text):
    with open(f'{here}/{name}', 'w') as f: f.write(text)
    if text.startswith('#!'): os.chmod(f'{here}/{name}', 0o755)
    return f'{here}/{name}'

many = ''.join(f'(define (f{i} x) (if (null? x) (g) (cons (vector-ref (car x) {i}) (f{i} (cdr x)))))\n' for i in range(400)) + '(define (g) (list f1 f399))\n'
write('core.scm', '(print "x")\n')                                                      # goes to .tower
write('r7rs.scm', '(import (scheme base) (scheme write))\n(write "x")\n')               # to TMPDIR
write('parts.scm', '(import (scheme base) (scheme write))\n' + many + '(write (f7 (list)))\n')
write('module.scm', '(export h)\n(define (h) 1)\n')
write('user.scm', '(import "module.scm")\n(print (h))\n')

os.environ.pop('TOWER_STORE', None)     # what is in the store is not compiled, so there would be nothing to interrupt
compiles = 'case " $* " in *" -c "*) ;; *) exec gcc "$@" ;; esac\n'
killed = write('killed', '#!/bin/sh\n' + compiles + 'kill -9 $$\n')
second = write('second', '#!/bin/sh\n' + compiles + 'case "$*" in *-DPART=1" "*) exit 1 ;; esac\nexec gcc "$@"\n')
sleeps = '#!/bin/sh\n' + compiles + f'[ -f {top}/prepare ] || {{ touch {top}/started; sleep 2; }}; exec gcc "$@"\n'
slow, slow_library = write('slow', sleeps), write('slow-library', sleeps)

# "--archive" makes a directory for the library in build/, or in TOWER_CACHE if that is not ours to write. Its name depends on CC.
# With `slow', programs find a library that is there already; `slow_library' is for ending the compilation of the library.
def options(CC): return subprocess.run(f'echo "{CC} -O2 " | cksum | cut -d" " -f1', shell=True, capture_output=True, text=True).stdout.strip()
names = [options(CC) for CC in (slow, slow_library)]
def in_build():
    def complete(f): return f.endswith('.lock') or f.endswith(('.hash', '.leaves')) and os.path.exists(f[:f.rindex('.')])
    return [f for name in names for f in glob.glob(f'{root}/build/*-{name}.a.*') if not complete(f)]

def leftovers():
    return os.listdir(scratch) + glob.glob(here + '/.tower/**/new-*', recursive=True) + glob.glob(here + '/*.tower') + in_build()

def alive(group):
    try: os.killpg(group, 0); return True
    except ProcessLookupError: return False

# when(process): called while it runs; it sends a signal. status: those that are right, or None if all but 0 are
def check(what, arguments, CC='gcc', when=None, status=(65,), **more):
    global wrong, number
    number += 1
    shutil.rmtree(here + '/.tower', ignore_errors=True)
    if os.path.exists(top + '/started'): os.remove(top + '/started')
    environment = {**os.environ, 'CC': CC, 'TMPDIR': scratch, 'JOBS': '2', **more.pop('environment', {})}
    environment.pop('TOWER_CACHE', None)
    p = subprocess.Popen([tower, *arguments], cwd=here, env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         start_new_session=True, **more)
    if when: when(p)
    out = p.communicate(timeout=600)[0].decode()
    limit = time.time() + 120                       # gcc may still be at work, if only our compiler got the signal
    while alive(p.pid) and time.time() < limit: time.sleep(0.05)
    left = leftovers()
    if left or p.returncode == 0 or (status and p.returncode not in status):
        wrong += 1
        print(f'FAILED: {what}: status {p.returncode}, left: {left}\n{out[-500:]}')
        for x in left: shutil.rmtree(os.path.join(scratch, x), ignore_errors=True)

def wait_for(p, condition):
    limit = time.time() + 120
    while not condition() and p.poll() is None and time.time() < limit: time.sleep(0.002)

def to_all(number): return lambda p: os.killpg(p.pid, number)
def to_compiler(number): return lambda p: os.kill(p.pid, number)       # bin/tower has become the compiler, by exec
def while_gcc_runs(send): return lambda p: (wait_for(p, lambda: os.path.exists(top + '/started')), send(p))
def while_writing(send): return lambda p: (wait_for(p, leftovers), send(p))

write('prepare', ''); os.rename(here + '/prepare', top + '/prepare')
for program in 'core', 'parts':
    subprocess.run([tower, program + '.scm', '-o', 'x'], cwd=here, env={**os.environ, 'CC': slow}, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
os.remove(top + '/prepare')

for program in 'core', 'r7rs', 'parts', 'user':
    build = [program + '.scm', '-o', 'x']
    check(f'{program}, gcc fails', build, CC='false')
    check(f'{program}, gcc is killed', build, CC=killed)
    check(f'{program}, tower run, gcc fails', ['run', program + '.scm'], CC='false', status=None)
    check(f'{program}, --whole, gcc fails', ['--whole', *build], CC='false', status=None)
check('one part of several fails', ['parts.scm', '-o', 'x'], CC=second)
# As on a full disk, writing fails after so many bytes: Python lets its children ignore SIGXFSZ. (Else that is what ends us.)
for limit in 0, 20000:
    for ignored in True, False:
        for program in 'core', 'parts':
            check(f'{program}, no file of more than {limit} bytes', [program + '.scm', '-o', 'x'], restore_signals=not ignored, status=None,
                  preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit)))
for name in 'SIGINT', 'SIGTERM', 'SIGHUP':
    s = getattr(signal, name)
    for program in 'core', 'parts':
        build = [program + '.scm', '-o', 'x']
        check(f'{program}, {name} to all while gcc runs', build, CC=slow, when=while_gcc_runs(to_all(s)), status=None)
        if s != signal.SIGINT:                      # our compiler leaves that to gcc, as system() does
            check(f'{program}, {name} to our compiler while gcc runs', build, CC=slow, when=while_gcc_runs(to_compiler(s)), status=(-s,))
        check(f'{program}, {name} while we write C', build, when=while_writing(to_all(s)), status=None)
    check(f'the library, {name} to all while gcc runs', ['--archive', 'plain'], CC=slow_library, when=while_gcc_runs(to_all(s)), status=None)
    check(f'--whole, {name} to all while gcc runs', ['--whole', 'core.scm', '-o', 'x'], CC=slow, when=while_gcc_runs(to_all(s)), status=None)

# A signal in the moment when the directory is there, and our compiler has not noted it yet: from mkdtemp itself.
early = write('early.c', '#define _GNU_SOURCE\n#include <dlfcn.h>\n#include <signal.h>\nchar *mkdtemp(char *t)\n'
              '{ char *(*real)(char *) = (char *(*)(char *))dlsym(RTLD_NEXT, "mkdtemp"), *d = real(t); raise(SIGHUP); return d; }\n')
subprocess.run(['gcc', '-shared', '-fPIC', early, '-o', here + '/early.so'], check=True)
check('r7rs, SIGHUP when the directory is new', ['r7rs.scm', '-o', 'x'], environment={'LD_PRELOAD': here + '/early.so'}, status=(-signal.SIGHUP,))

shutil.rmtree(top)
for name in names:                                      # libraries for compilers that are gone
    for f in glob.glob(f'{root}/build/*-{name}.a*'): os.remove(f)
print(f'{number} builds that fail or are ended, {wrong} that leave something')
sys.exit(wrong > 0)
