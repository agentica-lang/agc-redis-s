## The sorted set commands. Every expected reply below is what Redis 8.4
## answered to the same requests.

import Table from "../../src/commands/table"
import {run_requests, talk} from "../support"
import {fresh} from "../../src/store/databases"
import Prop from "pkg/prop/prop"

WRONGTYPE = "-WRONGTYPE Operation against a key holding the wrong kind of value"
NOT_FLOAT = "-ERR value is not a valid float"
NOT_A_BOUND = "-ERR min or max is not a float"

def ask(requests: List[List[String]]) -> String = talk(requests).reply.decode("latin-1").unwrap!

def joined(lines: List[String]) -> String = "#{lines.join("\r\n")}\r\n"

# The options of ZADD one by one and together: CH counts the changed scores
# too, NX and XX skip, GT and LT keep the larger or smaller, INCR answers the
# new score or nil when it skipped; XX on a missing key creates nothing. The
# options are checked before the scores, and every score before the key.
def test_zadd_options() -> Result[Void]
  got = ask([
    ["ZADD", "z", "1", "a", "2", "b", "2", "c"],
    ["ZADD", "z", "CH", "3", "a", "9", "b", "1", "d"],
    ["ZADD", "z", "1", "x", "2", "x"],
    ["ZADD", "z", "NX", "100", "a", "5", "e"],
    ["ZADD", "z", "XX", "100", "a", "6", "f"],
    ["ZADD", "z", "GT", "CH", "200", "a", "1", "b", "7", "g"],
    ["ZADD", "z", "LT", "CH", "0", "a", "100", "b"],
    ["ZADD", "z", "INCR", "5", "a"],
    ["ZADD", "z", "INCR", "GT", "-5", "a"],
    ["ZADD", "z", "INCR", "XX", "5", "newone"],
    ["ZADD", "z", "INCR", "0", "a"],
    ["ZADD", "nokey", "XX", "1", "a"],
    ["ZADD", "nokey", "XX", "INCR", "1", "a"],
    ["ZINCRBY", "z", "1.5", "brandnew"],
    ["ZINCRBY", "z", "inf", "q"],
    ["ZINCRBY", "z", "-inf", "q"],
    ["ZADD", "z", "NX", "XX", "1", "a"],
    ["ZADD", "z", "GT", "LT", "1", "a"],
    ["ZADD", "z", "NX", "GT", "1", "a"],
    ["ZADD", "z", "INCR", "1", "a", "2", "b"],
    ["ZADD", "z", "1", "a", "2"],
    ["ZADD", "z", "NX", "CH"],
    ["ZADD", "z", "1"],
    ["ZADD", "z", "1", "a", "nan", "b"],
    ["ZINCRBY", "z", "abc", "a"],
    ["ZCARD", "z"],
  ])

  want = [
    ":3", ":3", ":1", ":1", ":0", ":2", ":1", "$1\r\n5", "$-1", "$-1", "$1\r\n5", ":0", "$-1", "$3\r\n1.5",
    "$3\r\ninf", "-ERR resulting score is not a number (NaN)",
    "-ERR XX and NX options at the same time are not compatible",
    "-ERR GT, LT, and/or NX options at the same time are not compatible",
    "-ERR GT, LT, and/or NX options at the same time are not compatible",
    "-ERR INCR option supports a single increment-element pair", "-ERR syntax error", "-ERR syntax error",
    "-ERR wrong number of arguments for 'zadd' command", NOT_FLOAT, NOT_FLOAT, ":9",
  ]

  Test.eq(got, joined(want))
end

# Equal scores order by member bytes (a byte above 127 last); bounds are open
# with `(`, an empty bound is 0, and a missing key answers as an empty sorted
# set. The key goes with its last member.
def test_scores_counts_and_ranks() -> Result[Void]
  got = ask([
    ["ZADD", "z", "0", "b", "0", "a", "0", "c", "0", "ab", "-1", "m", "1.5", "n", "inf", "top", "-inf", "bottom"],
    ["ZSCORE", "z", "n"],
    ["ZSCORE", "z", "none"],
    ["ZSCORE", "nokey", "a"],
    ["ZMSCORE", "z", "n", "none", "top"],
    ["ZMSCORE", "nokey", "a", "b"],
    ["ZCARD", "nokey"],
    ["ZCOUNT", "z", "-inf", "+inf"],
    ["ZCOUNT", "z", "(0", "1.5"],
    ["ZCOUNT", "z", "0", "(1.5"],
    ["ZCOUNT", "z", "(", "("],
    ["ZCOUNT", "z", "3", "1"],
    ["ZCOUNT", "z", "1e400", "inf"],
    ["ZCOUNT", "nokey", "1", "2"],
    ["ZCOUNT", "z", "abc", "1"],
    ["ZCOUNT", "z", "0x1", "1"],
    ["ZRANK", "z", "a"],
    ["ZRANK", "z", "ab"],
    ["ZRANK", "z", "c", "WITHSCORE"],
    ["ZREVRANK", "z", "bottom", "withscore"],
    ["ZRANK", "z", "none"],
    ["ZRANK", "z", "none", "WITHSCORE"],
    ["ZRANK", "nokey", "a", "withscore"],
    ["ZRANK", "z", "a", "foo"],
    ["ZRANK", "z", "a", "withscore", "x"],
    ["ZREM", "z", "a", "none", "a", "ab"],
    ["ZREM", "z", "none"],
    ["ZREM", "nokey", "a"],
    ["ZRANK", "z", "b"],
    ["ZADD", "one", "1", "m"],
    ["ZREM", "one", "m"],
    ["EXISTS", "one"],
    ["TYPE", "z"],
    ["ZADD", "high", "0", "ÿ", "0", "b", "0", "a"],
    ["ZRANK", "high", "ÿ"],
  ])

  want = [
    ":8", "$3\r\n1.5", "$-1", "$-1", "*3\r\n$3\r\n1.5\r\n$-1\r\n$3\r\ninf", "*2\r\n$-1\r\n$-1", ":0", ":8", ":1", ":4",
    ":0", ":0", ":1", ":0", NOT_A_BOUND, NOT_A_BOUND, ":2", ":3", "*2\r\n:5\r\n$1\r\n0", "*2\r\n:7\r\n$4\r\n-inf",
    "$-1", "*-1", "*-1", "-ERR syntax error", "-ERR wrong number of arguments for 'zrank' command", ":2", ":0", ":0",
    ":2", ":1", ":1", ":0", "+zset", ":3", ":2",
  ]

  Test.eq(got, joined(want))
end

# A sorted set command on another type answers WRONGTYPE, after a bad score or
# bound, and the other types' commands refuse a sorted set.
def test_wrong_type() -> Result[Void]
  got = ask([
    ["SET", "s", "x"],
    ["ZADD", "s", "1", "a"],
    ["ZADD", "s", "abc", "a"],
    ["ZADD", "s", "XX", "1", "a"],
    ["ZINCRBY", "s", "1", "a"],
    ["ZINCRBY", "s", "abc", "a"],
    ["ZSCORE", "s", "a"],
    ["ZMSCORE", "s", "a"],
    ["ZCARD", "s"],
    ["ZCOUNT", "s", "1", "2"],
    ["ZCOUNT", "s", "abc", "2"],
    ["ZRANK", "s", "a", "withscore"],
    ["ZRANK", "s", "a", "bad"],
    ["ZREM", "s", "a"],
    ["ZADD", "z", "1", "a"],
    ["SADD", "z", "m"],
    ["GET", "z"],
  ])

  want = [
    "+OK", WRONGTYPE, NOT_FLOAT, WRONGTYPE, WRONGTYPE, NOT_FLOAT, WRONGTYPE, WRONGTYPE, WRONGTYPE, WRONGTYPE,
    NOT_A_BOUND, WRONGTYPE, "-ERR syntax error", WRONGTYPE, ":1", WRONGTYPE, WRONGTYPE,
  ]

  Test.eq(got, joined(want))
end

# The words of one op: ZADD, ZREM or ZINCRBY of member m0..m9 with a score
# from -3 to 3.
def argv_for(op: List[Int]) -> List[Bytes]
  xs = op.concat([0, 0, 0])
  member = "m#{xs[1] % 10}"
  score = "#{xs[2] % 7 - 3}"
  words = case xs[0] % 3
    0 -> ["ZADD", "z", score, member]
    1 -> ["ZREM", "z", member]
    _ -> ["ZINCRBY", "z", score, member]
  end

  words.map do |w| w.bytes end
end

# The rank of each member in the model: by score, then by name.
def rank_line(model: Map[String, Int], member: String) -> String
  return "$-1" if not model.has_key?(member)

  ordered = model.keys.sort.sort_by do |name| model.get(name, 0) end
  ":#{ordered.index(member).unwrap!}"
end

# ZADD, ZREM and ZINCRBY on one sorted set against a model (a Map of member to
# score), then the rank of every member. Ten members reach both ways of a
# write: one insert in a big set, and one sort of a small one. 90 runs: it
# fails at 300 (the step limit).
def test_a_sorted_set_follows_a_model() -> Result[Void]
  table = Table.build()
  one_op = Prop.list(Prop.int(0, 255), 3)
  ops = Prop.list(one_op, 20)
  Prop.check(ops, Prop.Config(runs: 90)) do |list|
    model: Map[String, Int] = {}
    expected: List[String] = []
    for op in list
      xs = op.concat([0, 0, 0])
      member = "m#{xs[1] % 10}"
      score = xs[2] % 7 - 3
      case xs[0] % 3
        0 ->
          expected = expected.push(":#{model.put(member, score).size - model.size}")
          model = model.put(member, score)
        1 ->
          expected = expected.push(":#{model.size - model.delete(member).size}")
          model = model.delete(member)
        _ ->
          total = model.get(member, 0) + score
          expected = expected.push("$#{"#{total}".length}\r\n#{total}")
          model = model.put(member, total)
      end
    end

    names = (0...10).map do |n| "m#{n}" end
    asks = names.map do |name| ["ZRANK", "z", name].map do |w| w.bytes end end
    got = run_requests(table, fresh(), list.map(&argv_for).concat(asks))
    ranks = names.map do |name| rank_line(model, name) end
    want = expected.concat(ranks).map { |line| "#{line}\r\n" }.join("")
    Prop.eq(got.reply.decode("latin-1").unwrap!, want)
  end
end
