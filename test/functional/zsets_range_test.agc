## The range commands of sorted sets: ZRANGE and its older forms, ZLEXCOUNT,
## ZPOPMIN, ZPOPMAX and ZREMRANGEBY*. Every expected reply below is what Redis
## 8.4 answered to the same requests.

import {talk} from "../support"

WRONGTYPE = "-WRONGTYPE Operation against a key holding the wrong kind of value"
NOT_INT = "-ERR value is not an integer or out of range"
NOT_A_BOUND = "-ERR min or max is not a float"
NOT_A_LEX = "-ERR min or max not valid string range item"
SYNTAX = "-ERR syntax error"

def ask(requests: List[List[String]]) -> String = talk(requests).reply.decode("latin-1").unwrap!

def joined(lines: List[String]) -> String = "#{lines.join("\r\n")}\r\n"

# Ranks clamp to the set and count from the end when negative; REV turns the
# order and, by score, takes max first; LIMIT skips and counts, and a negative
# offset names nothing; the options are checked before the range.
def test_ranges_by_rank_and_score() -> Result[Void]
  got = ask([
    ["ZADD", "z", "1", "a", "2", "b", "3", "c", "4", "d", "5", "e", "1", "aa", "0", "z0", "inf", "top", "-inf", "bot"],
    ["ZRANGE", "z", "0", "-1"],
    ["ZRANGE", "z", "2", "4", "REV", "WITHSCORES"],
    ["ZRANGE", "z", "-3", "-1"],
    ["ZRANGE", "z", "5", "2"],
    ["ZRANGE", "z", "100", "200"],
    ["ZRANGE", "z", "-100", "1"],
    ["ZREVRANGE", "z", "0", "2", "WITHSCORES"],
    ["ZRANGE", "z", "(1", "4", "BYSCORE", "WITHSCORES"],
    ["ZRANGE", "z", "4", "(1", "BYSCORE", "REV"],
    ["ZRANGE", "z", "-inf", "+inf", "BYSCORE", "LIMIT", "2", "3"],
    ["ZRANGE", "z", "-inf", "+inf", "BYSCORE", "LIMIT", "-1", "3"],
    ["ZRANGE", "z", "+inf", "-inf", "BYSCORE", "REV", "LIMIT", "1", "2"],
    ["ZRANGEBYSCORE", "z", "1", "3", "WITHSCORES"],
    ["ZREVRANGEBYSCORE", "z", "(3", "-inf", "LIMIT", "1", "2"],
    ["ZRANGE", "z", "0", "-1", "LIMIT", "0", "1"],
    ["ZRANGE", "z", "0", "-1", "LIMIT", "0", "-1"],
    ["ZRANGE", "z", "0", "-1", "LIMIT", "5", "-1"],
    ["ZRANGE", "z", "0", "-1", "BYSCORE", "BYLEX"],
    ["ZRANGE", "z", "0", "-1", "REV", "REV"],
    ["ZRANGEBYSCORE", "z", "1", "3", "REV"],
    ["ZRANGE", "z", "0", "1", "LIMIT", "x", "1"],
    ["ZRANGE", "z", "x", "1"],
    ["ZRANGEBYSCORE", "z", "abc", "3"],
    ["ZRANGE", "nokey", "0", "-1"],
  ])

  want = [
    ":9",
    "*9\r\n$3\r\nbot\r\n$2\r\nz0\r\n$1\r\na\r\n$2\r\naa\r\n$1\r\nb\r\n$1\r\nc\r\n$1\r\nd\r\n$1\r\ne\r\n$3\r\ntop",
    "*6\r\n$1\r\nd\r\n$1\r\n4\r\n$1\r\nc\r\n$1\r\n3\r\n$1\r\nb\r\n$1\r\n2", "*3\r\n$1\r\nd\r\n$1\r\ne\r\n$3\r\ntop",
    "*0", "*0", "*2\r\n$3\r\nbot\r\n$2\r\nz0",
    "*6\r\n$3\r\ntop\r\n$3\r\ninf\r\n$1\r\ne\r\n$1\r\n5\r\n$1\r\nd\r\n$1\r\n4",
    "*6\r\n$1\r\nb\r\n$1\r\n2\r\n$1\r\nc\r\n$1\r\n3\r\n$1\r\nd\r\n$1\r\n4", "*3\r\n$1\r\nd\r\n$1\r\nc\r\n$1\r\nb",
    "*3\r\n$1\r\na\r\n$2\r\naa\r\n$1\r\nb", "*0", "*2\r\n$1\r\ne\r\n$1\r\nd",
    "*8\r\n$1\r\na\r\n$1\r\n1\r\n$2\r\naa\r\n$1\r\n1\r\n$1\r\nb\r\n$1\r\n2\r\n$1\r\nc\r\n$1\r\n3",
    "*2\r\n$2\r\naa\r\n$1\r\na",
    "-ERR syntax error, LIMIT is only supported in combination with either BYSCORE or BYLEX",
    "*9\r\n$3\r\nbot\r\n$2\r\nz0\r\n$1\r\na\r\n$2\r\naa\r\n$1\r\nb\r\n$1\r\nc\r\n$1\r\nd\r\n$1\r\ne\r\n$3\r\ntop",
    "*9\r\n$3\r\nbot\r\n$2\r\nz0\r\n$1\r\na\r\n$2\r\naa\r\n$1\r\nb\r\n$1\r\nc\r\n$1\r\nd\r\n$1\r\ne\r\n$3\r\ntop",
    SYNTAX, SYNTAX, SYNTAX, NOT_INT, NOT_INT, NOT_A_BOUND, "*0",
  ]

  Test.eq(got, joined(want))
end

# Member ranges: `-` and `+`, `[` takes the member and `(` leaves it out. With
# different scores Redis walks its listpack: from the first member at or above
# the min, which must also be at or below the max, while they stay below it.
def test_ranges_by_member() -> Result[Void]
  got = ask([
    ["ZADD", "lex", "0", "a", "0", "b", "0", "c", "0", "d", "0", "e", "0", "f", "0", ""],
    ["ZRANGEBYLEX", "lex", "-", "+"],
    ["ZRANGEBYLEX", "lex", "[b", "(e"],
    ["ZRANGEBYLEX", "lex", "(b", "[e", "LIMIT", "1", "2"],
    ["ZRANGEBYLEX", "lex", "(c", "[c"],
    ["ZREVRANGEBYLEX", "lex", "[e", "(b"],
    ["ZRANGE", "lex", "[e", "(b", "BYLEX", "REV"],
    ["ZLEXCOUNT", "lex", "[b", "(e"],
    ["ZRANGEBYLEX", "lex", "-", "+", "WITHSCORES"],
    ["ZRANGEBYLEX", "lex", "a", "b"],
    ["ZLEXCOUNT", "lex", "-x", "+"],
    ["ZADD", "mixed", "1", "a", "2", "b", "3", "c", "0", "z"],
    ["ZRANGEBYLEX", "mixed", "-", "[b"],
    ["ZLEXCOUNT", "mixed", "[b", "[z"],
    ["ZREVRANGEBYLEX", "mixed", "[c", "-"],
    ["ZADD", "walk", "0", "a", "1", "y", "2", "c"],
    ["ZRANGEBYLEX", "walk", "[b", "[c"],
    ["ZLEXCOUNT", "walk", "[b", "[c"],
    ["ZADD", "w", "0", "a", "1", "z", "2", "b", "3", "y", "4", "c"],
    ["ZRANGEBYLEX", "w", "[a", "[c", "LIMIT", "2", "1"],
    ["ZRANGEBYLEX", "w", "[a", "[c", "LIMIT", "1", "5"],
    ["ZREVRANGEBYLEX", "w", "[c", "[a", "LIMIT", "1", "5"],
  ])

  want = [
    ":7", "*7\r\n$0\r\n\r\n$1\r\na\r\n$1\r\nb\r\n$1\r\nc\r\n$1\r\nd\r\n$1\r\ne\r\n$1\r\nf",
    "*3\r\n$1\r\nb\r\n$1\r\nc\r\n$1\r\nd", "*2\r\n$1\r\nd\r\n$1\r\ne", "*0", "*3\r\n$1\r\ne\r\n$1\r\nd\r\n$1\r\nc",
    "*3\r\n$1\r\ne\r\n$1\r\nd\r\n$1\r\nc", ":3",
    "-ERR syntax error, WITHSCORES not supported in combination with BYLEX", NOT_A_LEX, NOT_A_LEX, ":4", "*0", ":4",
    "*0", ":3", "*0", ":0", ":5", "*1\r\n$1\r\nb", "*0", "*4\r\n$1\r\ny\r\n$1\r\nb\r\n$1\r\nz\r\n$1\r\na",
  ]

  Test.eq(got, joined(want))
end

# The pops take from either end and answer the member and the score; the
# removals count what they took, and the key goes with its last member. The
# arguments are read before the type of the key.
def test_pops_and_removals() -> Result[Void]
  got = ask([
    ["ZADD", "z", "1", "a", "2", "b", "3", "c", "4", "d", "5", "e"],
    ["ZPOPMIN", "z"],
    ["ZPOPMAX", "z", "2"],
    ["ZPOPMIN", "z", "0"],
    ["ZPOPMIN", "z", "-1"],
    ["ZPOPMIN", "z", "1", "2"],
    ["ZPOPMAX", "z", "100"],
    ["EXISTS", "z"],
    ["ZPOPMIN", "nokey"],
    ["ZADD", "r", "1", "a", "2", "b", "3", "c", "4", "d", "5", "e", "6", "f"],
    ["ZREMRANGEBYRANK", "r", "0", "1"],
    ["ZREMRANGEBYRANK", "r", "-1", "-1"],
    ["ZREMRANGEBYRANK", "r", "5", "10"],
    ["ZREMRANGEBYSCORE", "r", "(3", "4"],
    ["ZRANGE", "r", "0", "-1"],
    ["ZREMRANGEBYRANK", "r", "x", "1"],
    ["ZREMRANGEBYSCORE", "r", "abc", "1"],
    ["ZREMRANGEBYSCORE", "r", "-inf", "+inf"],
    ["EXISTS", "r"],
    ["ZADD", "l", "0", "a", "0", "b", "0", "c", "0", "d"],
    ["ZREMRANGEBYLEX", "l", "[b", "(d"],
    ["ZREMRANGEBYLEX", "l", "a", "b"],
    ["ZRANGE", "l", "0", "-1"],
    ["ZREMRANGEBYLEX", "nokey", "-", "+"],
    ["SET", "s", "x"],
    ["ZRANGE", "s", "0", "1"],
    ["ZRANGE", "s", "x", "1"],
    ["ZRANGEBYLEX", "s", "a", "b"],
    ["ZLEXCOUNT", "s", "-", "+"],
    ["ZPOPMIN", "s", "0"],
    ["ZPOPMIN", "s", "x"],
    ["ZREMRANGEBYRANK", "s", "0", "1"],
    ["ZREMRANGEBYLEX", "s", "-", "+"],
  ])

  want = [
    ":5", "*2\r\n$1\r\na\r\n$1\r\n1", "*4\r\n$1\r\ne\r\n$1\r\n5\r\n$1\r\nd\r\n$1\r\n4", "*0",
    "-ERR value is out of range, must be positive", SYNTAX, "*4\r\n$1\r\nc\r\n$1\r\n3\r\n$1\r\nb\r\n$1\r\n2", ":0",
    "*0", ":6", ":2", ":1", ":0", ":1", "*2\r\n$1\r\nc\r\n$1\r\ne", NOT_INT, NOT_A_BOUND, ":2", ":0", ":4", ":2",
    NOT_A_LEX, "*2\r\n$1\r\na\r\n$1\r\nd", ":0", "+OK", WRONGTYPE, NOT_INT, NOT_A_LEX, WRONGTYPE, WRONGTYPE,
    "-ERR value is out of range, must be positive", WRONGTYPE, WRONGTYPE,
  ]

  Test.eq(got, joined(want))
end
