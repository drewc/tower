#!/usr/bin/env python3
"""Gerbil's own HTTP server (:std/net/http/server, unchanged), built by Gerbil on Gambit and by Gerbil on Tower.

    bench/gerbil-httpd/run.py NAME=PROGRAM[:HOW[:GAMBOPT]] ...

    HOW   processes   N processes with one listener each, which share the port (SO_REUSEPORT): the only way with Gambit
          threads     one process with N listeners and TOWER_CORES=N

    --cores N,N     1,2,4      --runs N   rounds, in each of which all have their turn; the median counts: 5
    --seconds X     2.5        --connections N   64      --json FILE   all samples

The server has one processor of each of its cores, the clients (../http/load.c, which compares every byte) have other cores.
Memory: the proportional part (PSS) of all processes, after the load. The programs are built with
    gxc -exe -O -full-program-optimization -o server server.ss"""
import argparse, json, os, signal, socket, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
LOADS = [('hello', 'keep'), ('hello', 'close'), ('json', 'keep'), ('file', 'keep')]


def cores():
    seen = {}
    for c in sorted(os.sched_getaffinity(0)):
        with open(f'/sys/devices/system/cpu/cpu{c}/topology/thread_siblings_list') as f: seen.setdefault(f.read(), []).append(c)
    return list(seen.values())


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def fetch(port, path):
    with socket.create_connection(('127.0.0.1', port), 5) as s:
        s.sendall(f'GET /{path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n'.encode())
        data = b''
        while part := s.recv(65536): data += part
    head, body = data.split(b'\r\n\r\n', 1)
    if b' 200 ' not in head.split(b'\r\n')[0] or b'chunked' in head.lower(): sys.exit(f'/{path}: {head}')
    return body


def listening(port):
    with open('/proc/net/tcp') as f: return sum(1 for l in f if f':{port:04X} ' in l and l.split()[3] == '0A')


def start(program, how, options, port, n, cpus, log):
    directory = os.path.dirname(os.path.abspath(program))
    environment = {k: v for k, v in os.environ.items() if k not in ('GAMBOPT', 'TOWER_CORES')}
    if options: environment['GAMBOPT'] = options
    def one(args, cpus): return subprocess.Popen([os.path.abspath(program), str(port), *args], cwd=directory, env=environment, stdout=log, stderr=log,
                                                 preexec_fn=lambda: os.sched_setaffinity(0, cpus))
    if how == 'threads':
        environment['TOWER_CORES'] = str(n)
        l = [one([str(n)], cpus[:n])]
    else:
        environment['TOWER_CORES'] = '1'
        l = [one(['1'], [c]) for c in cpus[:n]]
    end = time.time() + 30
    while listening(port) < n:
        if time.time() > end or any(p.poll() is not None for p in l): sys.exit(f'{program} does not start')
        time.sleep(.05)
    return l


def pss(l):
    total = 0
    for p in l:
        with open(f'/proc/{p.pid}/smaps_rollup') as f: total += next(int(x.split()[1]) for x in f if x.startswith('Pss:'))
    return total / 1024


def cpu(l):
    t = 0
    for p in l:
        with open(f'/proc/{p.pid}/stat') as f: x = f.read().rsplit(')', 1)[1].split()
        t += (int(x[11]) + int(x[12])) / os.sysconf('SC_CLK_TCK')
    return t


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('systems', nargs='+'); p.add_argument('--cores', default='1,2,4'); p.add_argument('--runs', type=int, default=5)
    p.add_argument('--seconds', type=float, default=2.5); p.add_argument('--connections', type=int, default=64); p.add_argument('--json')
    a = p.parse_args()
    systems = []
    for s in a.systems:
        name, rest = s.split('=', 1)
        program, how, options = (rest.split(':', 2) + ['', ''])[:3]
        systems.append((name, program, how or 'processes', options))
    all_cores = cores(); half = len(all_cores) // 2
    clients, servers = sum(all_cores[:half], []), [c[0] for c in all_cores[half:]]
    numbers = [int(n) for n in a.cores.split(',')]
    if max(numbers) > len(servers): sys.exit(f'only {len(servers)} cores for the server')
    samples, memory = {}, {}
    print(f'servers on processors {servers}, clients on {clients}, {a.connections} connections, {a.seconds:g} s each, {a.runs} rounds, load average {os.getloadavg()[0]:.1f}', flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(['gcc', '-O2', '-pthread', f'{HERE}/../http/load.c', '-o', f'{tmp}/load'], check=True)
        for run in range(a.runs):
            for n in numbers:
                turn = (run + n) % len(systems)
                for name, program, how, options in systems[turn:] + systems[:turn]:
                    port = free_port()
                    with open(f'{tmp}/log', 'w+') as log:
                        l = start(program, how, options, port, n, servers, log)
                        try:
                            for path, mode in LOADS:
                                body = fetch(port, path)
                                if path == 'hello' and body != b'hello, world\n': sys.exit(f'{name}: {body}')
                                if path == 'file':
                                    with open(f'{HERE}/page.txt', 'rb') as f: same = f.read() == body
                                    if not same: sys.exit(f'{name}: /file differs')
                                if path == 'json':
                                    items = json.loads(body)
                                    if items != [{'id': i, 'name': f'item {i}', 'price': i * 1.25, 'tags': ['a', 'b', str(i * i)], 'sold': i % 2 == 0} for i in range(100)]: sys.exit(f'{name}: /json: {body[:200]}')
                                with open(f'{tmp}/body', 'wb') as f: f.write(body)
                                before = cpu(l)
                                r = subprocess.run([f'{tmp}/load', '-p', str(port), '-c', str(a.connections), '-t', str(len(clients)), '-a', ','.join(map(str, clients)), '-s', str(a.seconds), '-w', '.5',
                                                    *(['-k'] if mode == 'keep' else []), f'/{path}=@{tmp}/body'], capture_output=True, text=True)
                                if r.returncode or not r.stdout: sys.exit(f'{name}, {n} cores, /{path} {mode}: {r.stderr[:600]}')
                                x = json.loads(r.stdout); x['cpu'] = (cpu(l) - before) / max(1, x['all']) * 1e6
                                samples.setdefault((path, mode, n, name), []).append(x)
                            memory.setdefault((n, name), []).append(pss(l))
                        finally:
                            for q in l: q.send_signal(signal.SIGTERM)
                            for q in l: q.wait()
            print(f'round {run + 1} done', file=sys.stderr, flush=True)
    middle = statistics.median
    names = [s[0] for s in systems]
    for path, mode in LOADS:
        print(f'\n/{path}, ' + ('kept connections' if mode == 'keep' else 'a connection for each request') + ': requests/s (lowest-highest); median and 99% latency in ms; processor time of a request in us; errors')
        for n in numbers:
            for name in names:
                l = samples[path, mode, n, name]; rates = [x['rate'] for x in l]
                print(f'  {n} cores  {name:22}{middle(rates):9.0f}  ({min(rates):.0f}-{max(rates):.0f})  {middle(x["p50"] for x in l) / 1000:7.2f} {middle(x["p99"] for x in l) / 1000:7.2f}  {middle(x["cpu"] for x in l):6.1f}  {sum(x["errors"] for x in l)}' + ('   (clients busy)' if max(x['busy'] for x in l) > .85 else ''))
    print('\nmemory in MB')
    for n in numbers: print(f'  {n} cores  ' + '  '.join(f'{name} {middle(memory[n, name]):.0f}' for name in names))
    if a.json:
        with open(a.json, 'w') as f: json.dump([dict(path=k[0], mode=k[1], cores=k[2], system=k[3], samples=v) for k, v in samples.items()], f)


main()
