"""redis-benchmark against agc-redis-s and a reference Redis, with the same flags.

Starts agc_redis_s.agc on 127.0.0.1, port 0. The reference Redis must already run on 127.0.0.1 at --redis-port; the
script never picks a port for it, so it cannot hit another server by mistake. Each case runs --runs times, the two
servers in turn, each after a FLUSHALL, and the script prints the machine, the versions and a Markdown table of the
medians: requests per second, p50 and the ratio to Redis. The defaults take under a minute on a quiet 4-core machine.

    python3 tools/bench.py --redis-port 6390        # or: make bench REDIS_PORT=6390
"""

import argparse
import csv
import io
import os
import shutil
import socket
import statistics
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "integration"))

TESTS = "ping,set,get,incr,lpush,lpop,sadd,hset,mset"
SERVERS = ["agc-redis-s", "Redis"]


def modes(requests, pipelined_requests):
    """Each mode: its name and the redis-benchmark arguments after the connection ones."""
    return [
        ("-c 50", ["-c", "50", "-n", str(requests)]),
        ("-c 50 -P 16", ["-c", "50", "-P", "16", "-n", str(pipelined_requests)]),
    ]


def parse_csv(text):
    """The rows of `redis-benchmark --csv`: test name to (requests per second, p50 in ms)."""
    rows = [row for row in csv.reader(io.StringIO(text)) if row and row[0] != "test"]
    return {row[0]: (float(row[1]), float(row[4])) for row in rows}


def table(results, mode_names):
    """`results` maps (server, mode, test) to the (rps, p50) of each run; one row per test and mode, the medians."""
    lines = [
        "| Command | Flags | agc-redis-s req/s | Redis req/s | Ratio | agc-redis-s p50 ms | Redis p50 ms |",
        "|---|---|--:|--:|--:|--:|--:|",
    ]
    tests = []
    for _, _, test in results:
        if test not in tests:
            tests.append(test)
    for mode in mode_names:
        for test in tests:
            runs = [results.get((server, mode, test)) for server in SERVERS]
            if not all(runs):
                continue
            (ours_rps, ours_p50), (redis_rps, redis_p50) = [
                (statistics.median(r for r, _ in run), statistics.median(p for _, p in run)) for run in runs
            ]
            lines.append(
                "| %s | %s | %.0f | %.0f | %.2f | %.3f | %.3f |"
                % (test, mode, ours_rps, redis_rps, ours_rps / redis_rps, ours_p50, redis_p50)
            )
    return "\n".join(lines)


def command(port, *words):
    """One request on a new connection: a simple reply's text or a bulk reply's bytes."""
    with socket.create_connection(("127.0.0.1", port), timeout=10) as sock:
        sock.sendall(b"*%d\r\n" % len(words) + b"".join(b"$%d\r\n%s\r\n" % (len(w), w) for w in words))
        reply = sock.makefile("rb")
        line = reply.readline().rstrip(b"\r\n")
        if line.startswith(b"-") or not line:
            raise RuntimeError("port %d answered %r" % (port, line))
        return reply.read(int(line[1:])) if line.startswith(b"$") else line[1:]


def benchmark(port, args):
    out = subprocess.run(
        ["redis-benchmark", "-h", "127.0.0.1", "-p", str(port), "--csv", "-t", TESTS, *args],
        capture_output=True,
        text=True,
        timeout=600,
        check=True,
    ).stdout
    return parse_csv(out)


def machine():
    """The CPU model, the cores and the RAM; never the host name or an address."""
    model, cores = "?", set()
    core = {}
    with open("/proc/cpuinfo") as cpuinfo:
        for line in cpuinfo:
            name, _, value = line.partition(":")
            name, value = name.strip(), value.strip()
            if name == "model name":
                model = value
            elif name in ("physical id", "core id"):
                core[name] = value
            elif not name and core:
                cores.add(tuple(sorted(core.items())))
                core = {}
    with open("/proc/meminfo") as meminfo:
        kib = int(next(line for line in meminfo if line.startswith("MemTotal:")).split()[1])
    return "%s, %d cores / %d threads, %.0f GiB RAM" % (model, len(cores) or os.cpu_count(), os.cpu_count(), kib / 2**20)


def version(*argv):
    return subprocess.run(list(argv), capture_output=True, text=True).stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--redis-port", type=int, required=True, help="the reference Redis, already running")
    parser.add_argument("--agentica", default="agentica")
    parser.add_argument("--schedulers", type=int, help="AGENTICA_SCHEDULERS of the server; default one per thread")
    parser.add_argument("--shards", type=int, default=1)
    parser.add_argument("--requests", type=int, default=20000, help="per unpipelined case")
    parser.add_argument("--pipelined-requests", type=int, default=100000, help="per pipelined case")
    parser.add_argument("--runs", type=int, default=3)
    options = parser.parse_args()
    if shutil.which("redis-benchmark") is None:
        sys.exit("redis-benchmark is not installed")

    os.environ["AGENTICA"] = options.agentica
    if options.schedulers:
        os.environ["AGENTICA_SCHEDULERS"] = str(options.schedulers)
    from server import Server

    redis_info = command(options.redis_port, b"INFO", b"server").decode()
    redis_version = next(line for line in redis_info.splitlines() if line.startswith("redis_version:")).split(":")[1]
    mode_list = modes(options.requests, options.pipelined_requests)
    results = {}
    started, load = time.time(), os.getloadavg()[0]
    server = Server("--shards", str(options.shards))
    try:
        ports = {"agc-redis-s": server.port, "Redis": options.redis_port}
        for _ in range(options.runs):
            for mode, args in mode_list:
                for name in SERVERS:
                    command(ports[name], b"FLUSHALL")
                    for test, row in benchmark(ports[name], args).items():
                        results.setdefault((name, mode, test), []).append(row)
    finally:
        server.stop()
    print("- Machine: %s" % machine())
    print("- Agentica %s, --shards %d; Redis %s; %s" % (
        version(options.agentica, "--version"), options.shards, redis_version, version("redis-benchmark", "--version")))
    print("- Load average (1 min): %.1f before, %.1f after; the median of %d runs per case; %.0f s in all" % (
        load, os.getloadavg()[0], options.runs, time.time() - started))
    print()
    print(table(results, [mode for mode, _ in mode_list]))


if __name__ == "__main__":
    main()
