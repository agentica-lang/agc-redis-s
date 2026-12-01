## MULTI, EXEC, DISCARD, WATCH and UNWATCH, on the shards of `exchange`. The
## replies are Redis 8.4's for the same requests.

import Cluster from "../../src/shards/cluster"
import Engine from "../../src/commands/engine"
import Table from "../../src/commands/table"
import {SHARDS, talk} from "../support"
import {fresh} from "../../src/store/databases"

# A request of one of two clients, at a time of the clock.
struct Step
  who: Int
  words: List[String]
  now_ms: Int = 0
end

# a, b and c are on three shards: EXEC lends from all of them. SELECT in the
# queue stays after EXEC, and an error in the queue does not stop the rest.
def test_exec_runs_the_queue_on_every_shard() -> Result[Void]
  result = talk([
    ["MULTI"],
    ["SET", "a", "1"],
    ["INCR", "a"],
    ["LPUSH", "b", "x"],
    ["INCR", "b"],
    ["MSET", "c", "3", "b2", "y"],
    ["SELECT", "2"],
    ["SET", "a", "in2"],
    ["EXEC"],
    ["GET", "a"],
    ["SELECT", "0"],
    ["MGET", "a", "b2", "c"],
  ])

  queued = "+OK\r\n" + "+QUEUED\r\n" * 7
  ran = (
    "*7\r\n+OK\r\n:2\r\n:1\r\n-WRONGTYPE Operation against a key holding the wrong kind of value\r\n+OK\r\n+OK\r\n+OK\r\n"
  )

  after = "$3\r\nin2\r\n+OK\r\n*3\r\n$1\r\n2\r\n$1\r\ny\r\n$1\r\n3\r\n"
  try Test.eq(result.reply, (queued + ran + after).bytes)
  Test.eq(result.session.multi, false)
end

# Errors while queuing: a nested MULTI and WATCH are refused without harm, an
# unknown command or a wrong arity makes EXEC run nothing.
def test_a_refused_request_aborts_the_transaction() -> Result[Void]
  result = talk([
    ["EXEC"],
    ["DISCARD"],
    ["MULTI"],
    ["MULTI"],
    ["WATCH", "a"],
    ["SET", "a", "1"],
    ["GET"],
    ["CLIENT", "NOPE"],
    ["EXEC"],
    ["GET", "a"],
    ["MULTI"],
    ["SET", "a", "1"],
    ["DISCARD"],
    ["MULTI"],
    ["EXEC"],
  ])

  without = "-ERR EXEC without MULTI\r\n-ERR DISCARD without MULTI\r\n"
  refusals = (
    "+OK\r\n-ERR MULTI calls can not be nested\r\n-ERR WATCH inside MULTI is not allowed\r\n+QUEUED\r\n" +
    "-ERR wrong number of arguments for 'get' command\r\n" +
    "-ERR unknown subcommand 'NOPE'. Try CLIENT HELP.\r\n"
  )

  aborted = "-EXECABORT Transaction discarded because of previous errors.\r\n$-1\r\n"
  Test.eq(result.reply, (without + refusals + aborted + "+OK\r\n+QUEUED\r\n+OK\r\n+OK\r\n*0\r\n").bytes)
end

# A write to a watched key, by anyone and even of the same value, makes EXEC
# answer a null array; a write that changes nothing (SETNX on a key that is
# there) and FLUSHALL with the key missing do not.
def test_exec_fails_when_a_watched_key_changed() -> Result[Void]
  same = run_steps([
    Step(who: 1, words: ["SET", "a", "1"]),
    Step(who: 0, words: ["WATCH", "a", "b"]),
    Step(who: 1, words: ["SET", "a", "1"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["SET", "b", "2"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 0, words: ["EXISTS", "b"]),
  ])

  try Test.eq(same, ["+OK", "+OK", "+OK", "+OK", "+QUEUED", "*-1", ":0"])
  untouched = run_steps([
    Step(who: 1, words: ["SET", "a", "1"]),
    Step(who: 0, words: ["WATCH", "a", "m"]),
    Step(who: 1, words: ["SETNX", "a", "2"]),
    Step(who: 1, words: ["SELECT", "1"]),
    Step(who: 1, words: ["SET", "m", "1"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["PING"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 0, words: ["WATCH", "m"]),
    Step(who: 1, words: ["FLUSHALL"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  try Test.eq(
    untouched,
    ["+OK", "+OK", ":0", "+OK", "+OK", "+OK", "+QUEUED", "*1\r\n+PONG", "+OK", "+OK", "+OK", "*0"],
  )

  flushed = run_steps([
    Step(who: 1, words: ["SET", "e", "1"]),
    Step(who: 0, words: ["WATCH", "e"]),
    Step(who: 1, words: ["FLUSHDB"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  Test.eq(flushed, ["+OK", "+OK", "+OK", "+OK", "*-1"])
end

# A command that names no key (ZUNIONSTORE) changes only the keys whose value
# changed; DEL of a key already expired at WATCH changes nothing; a watched key
# deleted and set again to the same value has changed.
def test_only_keys_that_changed_count() -> Result[Void]
  other = run_steps([
    Step(who: 0, words: ["SET", "a", "1"]),
    Step(who: 0, words: ["WATCH", "a", "a"]),
    Step(who: 0, words: ["WATCH", "a", "d"]),
    Step(who: 1, words: ["ZADD", "z", "1", "m"]),
    Step(who: 1, words: ["ZUNIONSTORE", "e", "1", "z"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 0, words: ["WATCH", "d"]),
    Step(who: 1, words: ["ZUNIONSTORE", "d", "1", "z"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  try Test.eq(other, ["+OK", "+OK", "+OK", ":1", ":1", "+OK", "*0", "+OK", ":1", "+OK", "*-1"])
  gone = run_steps([
    Step(who: 1, words: ["SET", "k", "v", "PX", "50"]),
    Step(who: 0, words: ["WATCH", "k"], now_ms: 100),
    Step(who: 1, words: ["DEL", "k"], now_ms: 100),
    Step(who: 0, words: ["MULTI"], now_ms: 100),
    Step(who: 0, words: ["EXEC"], now_ms: 100),
    Step(who: 1, words: ["SET", "r", "1"]),
    Step(who: 0, words: ["WATCH", "r"]),
    Step(who: 1, words: ["DEL", "r"]),
    Step(who: 1, words: ["SET", "r", "1"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  try Test.eq(gone, ["+OK", "+OK", ":0", "+OK", "*0", "+OK", "+OK", ":1", "+OK", "+OK", "*-1"])
  # The watched entry of r goes when r is deleted; a new WATCH of r by the
  # other client gets a new version, never the first client's.
  again = run_steps([
    Step(who: 0, words: ["SET", "r", "1"]),
    Step(who: 0, words: ["WATCH", "r"]),
    Step(who: 1, words: ["DEL", "r"]),
    Step(who: 1, words: ["WATCH", "r"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 1, words: ["MULTI"]),
    Step(who: 1, words: ["EXEC"]),
    Step(who: 0, words: ["SET", "k", "v", "PX", "50"]),
    Step(who: 0, words: ["WATCH", "k"], now_ms: 100),
    Step(who: 1, words: ["FLUSHDB"], now_ms: 100),
    Step(who: 0, words: ["MULTI"], now_ms: 100),
    Step(who: 0, words: ["EXEC"], now_ms: 100),
  ])

  Test.eq(again, ["+OK", "+OK", ":1", "+OK", "+OK", "*-1", "+OK", "*0", "+OK", "+OK", "+OK", "+OK", "*0"])
end

# A watched key that expires before EXEC counts as changed; UNWATCH and
# DISCARD forget the watched keys.
def test_expiry_unwatch_and_discard() -> Result[Void]
  expired = run_steps([
    Step(who: 1, words: ["SET", "x", "1", "PX", "100"]),
    Step(who: 0, words: ["WATCH", "x"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"], now_ms: 200),
  ])

  try Test.eq(expired, ["+OK", "+OK", "+OK", "*-1"])
  forgot = run_steps([
    Step(who: 0, words: ["WATCH", "i"]),
    Step(who: 1, words: ["SET", "i", "1"]),
    Step(who: 0, words: ["UNWATCH"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 0, words: ["WATCH", "j"]),
    Step(who: 1, words: ["SET", "j", "1"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["DISCARD"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  try Test.eq(forgot, ["+OK", "+OK", "+OK", "+OK", "*0", "+OK", "+OK", "+OK", "+OK", "+OK", "*0"])
  # A refused EXEC forgets the watched keys too, in a transaction or not;
  # SWAPDB changes a watched key even when both databases hold the same value.
  aborted = run_steps([
    Step(who: 0, words: ["WATCH", "a"]),
    Step(who: 0, words: ["EXEC", "x"]),
    Step(who: 1, words: ["SET", "a", "2"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
    Step(who: 1, words: ["SELECT", "1"]),
    Step(who: 1, words: ["SET", "a", "2"]),
    Step(who: 0, words: ["WATCH", "a"]),
    Step(who: 1, words: ["SWAPDB", "0", "1"]),
    Step(who: 0, words: ["MULTI"]),
    Step(who: 0, words: ["EXEC"]),
  ])

  abort = "-EXECABORT Transaction discarded because of: wrong number of arguments for 'exec' command"
  Test.eq(aborted, ["+OK", abort, "+OK", "+OK", "*0", "+OK", "+OK", "+OK", "+OK", "+OK", "*-1"])
end

# The replies of two clients of one cluster, each without its last CR LF.
def run_steps(steps: List[Step]) -> List[String]
  table = Table.build()
  cluster = Cluster.start(fresh(), SHARDS)
  clients = [Engine.client(1), Engine.client(2)]
  replies: List[String] = []
  for step in steps
    argv = step.words.map do |w| w.bytes end
    done = Cluster.run_all(table, cluster, clients[step.who], [argv], step.now_ms)
    cluster = done.cluster
    clients = clients.set(step.who, done.client)
    replies = replies.push(done.reply.take(done.reply.size - 2).decode("latin-1").unwrap!)
  end

  replies
end
