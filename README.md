# agc-redis-s

A Redis-compatible in-memory server, written in
[Agentica](https://github.com/agentica-lang/agentica).

## What it is

- A subset of Redis that speaks RESP2, so `redis-cli` and client libraries
  work with it.
- Memory only. One actor owns the data, as the single thread of Redis does;
  `--shards N` splits the keys across N actors by hash slot.
- Error texts are those of Redis.

## What it is not

No persistence (no RDB, no AOF), no Lua scripting, no cluster, no
replication. Persistence and Lua may come later through a native module.

## Run

```text
agentica agc_redis_s.agc --port 6379   # 0 picks a free port
agentica agc_redis_s.agc --shards 4    # actors that split the keys by hash slot
```

SIGTERM or SIGINT stops it as Redis does: no new clients, the queued replies
go out, and it exits 0 (1 if a shard failed). A second signal exits at once.

With more than one shard:

- A command on the keys of several shards (MSET, RENAME, SUNIONSTORE, ...) or
  on all keys (SCAN, KEYS, RANDOMKEY, FLUSHALL, SWAPDB) locks those shards
  while it runs. A write must finish in about 25 s (the 30 s a shard waits for
  its keys, less a 5 s margin); a later one changes nothing and the server
  closes the connection with no reply. A read that late still answers.
- SCAN, KEYS, RANDOMKEY, FLUSHALL and SWAPDB join every shard's keys on each
  call, which costs time in proportion to the number of keys. DBSIZE and INFO
  only add up the counts.

## Speed

`redis-benchmark` against this server and against Redis on the same machine,
with the same flags. These are the numbers as they are. The ratio is
agc-redis-s divided by Redis: 0.60 means 60 % of the requests per second of
Redis.

- Machine: AMD Ryzen 5 3550H (4 cores, 8 threads), 13 GiB RAM, Linux.
- agc-redis-s on Agentica 0.40.0, `--shards 1`, one scheduler per thread
  (the default). Redis 8.4.0, no persistence (`save ''`, `appendonly no`),
  one I/O thread.
  redis-benchmark 8.0.2.
- 50 clients. Without a pipeline: 20,000 requests per test. With
  `-P 16`: 100,000. One key per test (no `-r`).
- Each case ran 3 times, the two servers in turn (agc-redis-s first), each
  after a `FLUSHALL`; the table shows the median.
- The setups are not the same: agc-redis-s may use all 8 threads, Redis
  answers on one.
- The machine also runs 2 CI runners and other work (load near 6 on its
  8 threads most of the time). That work was paused for the run: the load
  was 0.7 before and 1.7 after. Take the numbers as a guide, not as exact.

Without a pipeline agc-redis-s answers about 60 % of the requests of Redis
(40 % for MSET); with `-P 16` 18 to 36 %. The p50 is 0.5 ms against
0.3 ms without a pipeline.

| Command | Flags | agc-redis-s req/s | Redis req/s | Ratio | agc-redis-s p50 ms | Redis p50 ms |
|---|---|--:|--:|--:|--:|--:|
| PING_INLINE | -c 50 | 55402 | 80321 | 0.69 | 0.455 | 0.327 |
| PING_MBULK | -c 50 | 56818 | 75472 | 0.75 | 0.455 | 0.311 |
| SET | -c 50 | 50761 | 84034 | 0.60 | 0.519 | 0.303 |
| GET | -c 50 | 54645 | 85106 | 0.64 | 0.487 | 0.303 |
| INCR | -c 50 | 54496 | 82988 | 0.66 | 0.495 | 0.303 |
| LPUSH | -c 50 | 50761 | 84034 | 0.60 | 0.535 | 0.303 |
| LPOP | -c 50 | 51680 | 83682 | 0.62 | 0.511 | 0.295 |
| SADD | -c 50 | 53619 | 84746 | 0.63 | 0.511 | 0.303 |
| HSET | -c 50 | 50891 | 84034 | 0.61 | 0.519 | 0.311 |
| MSET (10 keys) | -c 50 | 33613 | 84034 | 0.40 | 1.263 | 0.319 |
| PING_INLINE | -c 50 -P 16 | 373134 | 1030928 | 0.36 | 1.967 | 0.639 |
| PING_MBULK | -c 50 -P 16 | 326797 | 1176471 | 0.28 | 2.199 | 0.407 |
| SET | -c 50 -P 16 | 180832 | 694444 | 0.26 | 4.087 | 0.983 |
| GET | -c 50 -P 16 | 205339 | 900901 | 0.23 | 3.687 | 0.727 |
| INCR | -c 50 -P 16 | 184843 | 847458 | 0.22 | 4.103 | 0.807 |
| LPUSH | -c 50 -P 16 | 129199 | 719424 | 0.18 | 5.311 | 0.991 |
| LPOP | -c 50 -P 16 | 124688 | 666667 | 0.19 | 5.143 | 1.063 |
| SADD | -c 50 -P 16 | 162602 | 847458 | 0.19 | 4.487 | 0.807 |
| HSET | -c 50 -P 16 | 168634 | 704225 | 0.24 | 4.215 | 0.991 |
| MSET (10 keys) | -c 50 -P 16 | 63694 | 281690 | 0.23 | 11.519 | 2.567 |

Run it again with an empty Redis already running on another port. The
bench runs `FLUSHALL` on it, so it refuses a Redis that holds keys:

```text
make bench REDIS_PORT=6390
```

## Develop

Needs Agentica 0.40.0.

```text
make check fmt-check test integration
```

Read `AGENTS.md` for the layout and how to add a command.

## Status

| Phase | Scope | State |
|---|---|---|
| 0 | Layout, CI, PING and ECHO | done |
| 1 | RESP2 reader and writer | done |
| 2 | Connection and server commands | done |
| 3 | Strings | done |
| 4 | Keys and expiry | done |
| 5 | Hashes, lists, sets, sorted sets | in progress (hashes, lists and sets done; sorted sets: ZADD, ZINCRBY, ZREM, ZSCORE, ZMSCORE, ZCARD, ZCOUNT, ZLEXCOUNT, ZRANK, ZREVRANK, ZRANGE and its older forms, ZPOPMIN, ZPOPMAX, ZREMRANGEBYRANK, ZREMRANGEBYSCORE, ZREMRANGEBYLEX, ZUNION, ZINTER, ZDIFF and their STORE forms, ZRANDMEMBER, ZSCAN) |
| 6 | Transactions, pub/sub | in progress (transactions done: MULTI, EXEC, DISCARD, WATCH, UNWATCH) |
| 7 | Blocking list commands | planned |
| 8 | Compatibility and speed | in progress (speed numbers done) |

## License

MIT.
