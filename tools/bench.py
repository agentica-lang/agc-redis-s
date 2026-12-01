"""redis-benchmark against agc-redis-s and a reference Redis, with the same flags.

Starts agc_redis_s.agc on 127.0.0.1, port 0. The reference Redis must already run on 127.0.0.1 at --redis-port and
hold no keys: the script runs FLUSHALL on it, so it refuses a Redis with data, and leaves it empty. Each case runs --runs times, the two
servers in turn, each after a FLUSHALL, and the script prints the machine, the versions, the settings of Redis and a
Markdown table of the medians: requests per second, p50 and the ratio to Redis. The defaults take under a minute on a quiet 4-core machine.

    python3 tools/bench.py --redis-port 6390        # or: make bench REDIS_PORT=6390
"""

import argparse
import csv
import io
import os
import platform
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
    if any(len(row) < 5 for row in rows):
        raise ValueError("no p50 in the CSV of redis-benchmark; it needs redis-benchmark 6 or newer")
    return {row[0]: (float(row[1]), float(row[4])) for row in rows}


def table(results, mode_names, runs):
    """`results` maps (server, mode, test) to the (rps, p50) of each run; one row per test and mode, the medians.
    A case that lost a run on either server is left out."""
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
            cases = [results.get((server, mode, test)) for server in SERVERS]
            if any(case is None or len(case) < runs for case in cases):
                continue
            (ours_rps, ours_p50), (redis_rps, redis_p50) = [
                (statistics.median(r for r, _ in case), statistics.median(p for _, p in case)) for case in cases
            ]
            lines.append(
                "| %s | %s | %.0f | %.0f | %.2f | %.3f | %.3f |"
                % (test, mode, ours_rps, redis_rps, ours_rps / redis_rps, ours_p50, redis_p50)
            )
    return "\n".join(lines)


def command(port, *words):
    """One request on a new connection: a simple reply's text, a bulk reply's bytes, or a list of them."""
    with socket.create_connection(("127.0.0.1", port), timeout=10) as sock:
        sock.sendall(b"*%d\r\n" % len(words) + b"".join(b"$%d\r\n%s\r\n" % (len(w), w) for w in words))
        return read_reply(port, sock.makefile("rb"))


def read_reply(port, reply):
    line = reply.readline().rstrip(b"\r\n")
    if line.startswith(b"-") or not line:
        raise RuntimeError("port %d answered %r" % (port, line))
    if line.startswith(b"*"):
        return [read_reply(port, reply) for _ in range(int(line[1:]))]
    if line.startswith(b"$"):
        size = int(line[1:])
        if size < 0:
            return None
        data = reply.read(size)
        reply.readline()
        return data
    return line[1:]


def config_value(port, name):
    """CONFIG GET of one parameter, or "?" when that Redis does not know it."""
    reply = command(port, b"CONFIG", b"GET", name.encode())
    return reply[1].decode() if len(reply) == 2 else "?"


def flushall(port):
    """FLUSHALL; False, with a report, when the server does not answer."""
    try:
        command(port, b"FLUSHALL")
        return True
    except (OSError, RuntimeError) as error:
        print("port %d, FLUSHALL: %s" % (port, error), file=sys.stderr)
        return False


def benchmark(port, args):
    """The rows of one redis-benchmark call; a failed call is reported and gives none, so the other cases still count."""
    try:
        out = subprocess.run(
            ["redis-benchmark", "-h", "127.0.0.1", "-p", str(port), "--csv", "-t", TESTS, *args],
            capture_output=True,
            text=True,
            timeout=600,
            check=True,
        ).stdout
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        stderr = error.stderr or ""
        if isinstance(stderr, bytes):
            stderr = stderr.decode(errors="replace")
        print("port %d, %s: %s %s" % (port, " ".join(args), error, stderr), file=sys.stderr)
        return {}
    return parse_csv(out)


def machine():
    """The CPU model, the cores and the RAM; never the host name or an address."""
    try:
        return linux_machine()
    except OSError:
        return "%s, %d threads" % (platform.processor() or platform.machine(), os.cpu_count())


def linux_machine():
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
    parser.add_argument("--redis-port", type=int, required=True, help="an empty Redis, already running; the bench runs FLUSHALL on it")
    parser.add_argument("--agentica", default="agentica")
    parser.add_argument("--schedulers", type=int, help="AGENTICA_SCHEDULERS of the server; default one per thread")
    parser.add_argument("--shards", type=int, default=1)
    parser.add_argument("--requests", type=int, default=20000, help="per unpipelined case")
    parser.add_argument("--pipelined-requests", type=int, default=100000, help="per pipelined case")
    parser.add_argument("--runs", type=int, default=3)
    options = parser.parse_args()
    for tool in ("redis-benchmark", options.agentica):
        if shutil.which(tool) is None:
            sys.exit("%s is not installed" % tool)

    os.environ["AGENTICA"] = options.agentica
    if options.schedulers:
        os.environ["AGENTICA_SCHEDULERS"] = str(options.schedulers)
    from server import Server

    redis_info = command(options.redis_port, b"INFO", b"server").decode()
    redis_version = next(line for line in redis_info.splitlines() if line.startswith("redis_version:")).split(":")[1]
    if b"\r\ndb" in b"\r\n" + command(options.redis_port, b"INFO", b"keyspace"):
        sys.exit("the Redis on port %d holds keys; use an empty one, the bench runs FLUSHALL" % options.redis_port)
    settings = ", ".join(
        "%s %r" % (name, config_value(options.redis_port, name)) for name in ("save", "appendonly", "io-threads")
    )
    header = [
        "- Machine: %s" % machine(),
        "- Agentica %s, --shards %d; Redis %s (%s); %s" % (
            version(options.agentica, "--version"), options.shards, redis_version, settings,
            version("redis-benchmark", "--version")),
    ]
    mode_list = modes(options.requests, options.pipelined_requests)
    results = {}
    started, load = time.time(), os.getloadavg()[0]
    server = Server("--shards", str(options.shards))
    try:
        ports = {"agc-redis-s": server.port, "Redis": options.redis_port}
        for _ in range(options.runs):
            for mode, args in mode_list:
                for name in SERVERS:
                    if not flushall(ports[name]):
                        continue
                    for test, row in benchmark(ports[name], args).items():
                        results.setdefault((name, mode, test), []).append(row)
    finally:
        server.stop()
        flushall(options.redis_port)
    print("\n".join(header))
    print("- Load average (1 min): %.1f before, %.1f after; the median of %d runs per case; %.0f s in all" % (
        load, os.getloadavg()[0], options.runs, time.time() - started))
    print()
    print(table(results, [mode for mode, _ in mode_list], options.runs))


if __name__ == "__main__":
    main()
