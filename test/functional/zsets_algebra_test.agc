## ZUNION, ZINTER, ZDIFF and their STORE forms, ZRANDMEMBER and ZSCAN. Every
## expected reply below is what Redis 8.4 answered to the same requests, except
## the random picks and the scan pages, which are checked for their properties.

import Scan from "../../src/store/scan"
import {talk} from "../support"

WRONGTYPE = "-WRONGTYPE Operation against a key holding the wrong kind of value"
NOT_INT = "-ERR value is not an integer or out of range"
SYNTAX = "-ERR syntax error"

def ask(requests: List[List[String]]) -> String = talk(requests).reply.decode("latin-1").unwrap!

def joined(lines: List[String]) -> String = "#{lines.join("\r\n")}\r\n"

# The keys are walked smallest first, as Redis does. A set counts with each
# member at 1; WEIGHTS multiply (inf times 0 is 0, but in ZINTER only for the
# smallest key: a later NaN makes a sum 0 and leaves a MIN as it was);
# AGGREGATE picks SUM, MIN or MAX; ZDIFF keeps the scores of the first key. The
# keys are type-checked before the options; a STORE form replaces the
# destination and its deadline, and an empty result deletes it.
def test_union_inter_and_diff() -> Result[Void]
  got = ask([
    ["ZADD", "a", "1", "x", "2", "y", "3", "z"],
    ["ZADD", "b", "10", "y", "20", "z", "30", "w"],
    ["SADD", "s", "y", "q"],
    ["SET", "str", "v"],
    ["ZUNION", "2", "a", "b", "WITHSCORES"],
    ["ZUNION", "2", "a", "b", "WEIGHTS", "2", "0.5", "WITHSCORES"],
    ["ZUNION", "2", "a", "b", "AGGREGATE", "MIN", "WITHSCORES"],
    ["ZUNION", "2", "a", "b", "AGGREGATE", "max", "WITHSCORES"],
    ["ZUNION", "3", "a", "b", "s", "WITHSCORES"],
    ["ZINTER", "2", "a", "b", "WITHSCORES"],
    ["ZINTER", "3", "a", "b", "s", "WITHSCORES"],
    ["ZINTER", "2", "a", "nokey"],
    ["ZDIFF", "2", "a", "b", "WITHSCORES"],
    ["ZDIFF", "2", "b", "s"],
    ["ZDIFF", "2", "a", "b", "WEIGHTS", "1", "2"],
    ["ZDIFF", "1", "a", "AGGREGATE", "SUM"],
    ["ZUNION", "0", "a"],
    ["ZUNION", "-1", "a"],
    ["ZUNION", "x", "a"],
    ["ZUNION", "3", "a", "b"],
    ["ZUNION", "2", "a", "str"],
    ["ZUNION", "2", "a", "b", "WEIGHTS", "1"],
    ["ZUNION", "2", "a", "b", "WEIGHTS", "1", "abc"],
    ["ZUNION", "2", "a", "b", "AGGREGATE", "avg"],
    ["ZUNION", "2", "a", "b", "AGGREGATE"],
    ["ZUNION", "2", "a", "b", "FOO"],
    ["ZUNION", "2", "str", "a", "WEIGHTS", "x"],
    ["ZUNIONSTORE", "d", "2", "a", "b", "WEIGHTS", "1", "inf"],
    ["ZRANGE", "d", "0", "-1", "WITHSCORES"],
    ["ZUNIONSTORE", "d", "2", "a", "b", "WITHSCORES"],
    ["ZINTERSTORE", "d", "2", "a", "nokey"],
    ["EXISTS", "d"],
    ["SET", "d", "x"],
    ["EXPIRE", "d", "100"],
    ["ZUNIONSTORE", "d", "1", "a"],
    ["TTL", "d"],
    ["ZDIFFSTORE", "d", "2", "a", "b"],
    ["ZRANGE", "d", "0", "-1", "WITHSCORES"],
    ["ZUNIONSTORE", "d", "0", "a"],
    ["ZUNION", "2", "a", "b", "WEIGHTS", "inf", "-inf", "AGGREGATE", "SUM", "WITHSCORES"],
    ["ZUNIONSTORE", "str", "1", "a"],
    ["TYPE", "str"],
    ["ZINTER", "2", "a", "a", "WEIGHTS", "0", "inf", "WITHSCORES"],
    ["ZADD", "i1", "1", "f"],
    ["ZADD", "i2", "inf", "f", "1", "g"],
    ["ZINTER", "2", "i1", "i2", "WEIGHTS", "1", "0", "WITHSCORES"],
    ["ZINTER", "2", "i2", "i1", "WEIGHTS", "0", "1", "WITHSCORES"],
    ["ZINTER", "2", "i2", "i1", "WEIGHTS", "0", "1", "AGGREGATE", "MIN", "WITHSCORES"],
    ["ZADD", "ua", "inf", "m"],
    ["ZADD", "ub", "-inf", "m", "1", "x", "1", "y"],
    ["ZADD", "uc", "5", "m"],
    ["ZUNION", "3", "ua", "ub", "uc", "WITHSCORES"],
  ])

  want = [
    ":3", ":3", ":2", "+OK",
    "*8\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\ny\r\n$2\r\n12\r\n$1\r\nz\r\n$2\r\n23\r\n$1\r\nw\r\n$2\r\n30",
    "*8\r\n$1\r\nx\r\n$1\r\n2\r\n$1\r\ny\r\n$1\r\n9\r\n$1\r\nw\r\n$2\r\n15\r\n$1\r\nz\r\n$2\r\n16",
    "*8\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\ny\r\n$1\r\n2\r\n$1\r\nz\r\n$1\r\n3\r\n$1\r\nw\r\n$2\r\n30",
    "*8\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\ny\r\n$2\r\n10\r\n$1\r\nz\r\n$2\r\n20\r\n$1\r\nw\r\n$2\r\n30",
    "*10\r\n$1\r\nq\r\n$1\r\n1\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\ny\r\n$2\r\n13\r\n$1\r\nz\r\n$2\r\n23\r\n$1\r\nw\r\n$2\r\n30",
    "*4\r\n$1\r\ny\r\n$2\r\n12\r\n$1\r\nz\r\n$2\r\n23", "*2\r\n$1\r\ny\r\n$2\r\n13", "*0", "*2\r\n$1\r\nx\r\n$1\r\n1",
    "*2\r\n$1\r\nz\r\n$1\r\nw", SYNTAX, SYNTAX, "-ERR at least 1 input key is needed for 'zunion' command",
    "-ERR at least 1 input key is needed for 'zunion' command", NOT_INT, SYNTAX, WRONGTYPE, SYNTAX,
    "-ERR weight value is not a float", SYNTAX, SYNTAX, SYNTAX, WRONGTYPE, ":4",
    "*8\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\nw\r\n$3\r\ninf\r\n$1\r\ny\r\n$3\r\ninf\r\n$1\r\nz\r\n$3\r\ninf", SYNTAX, ":0",
    ":0", "+OK", ":1", ":3", ":-1", ":1", "*2\r\n$1\r\nx\r\n$1\r\n1",
    "-ERR at least 1 input key is needed for 'zunionstore' command",
    "*8\r\n$1\r\nw\r\n$4\r\n-inf\r\n$1\r\ny\r\n$1\r\n0\r\n$1\r\nz\r\n$1\r\n0\r\n$1\r\nx\r\n$3\r\ninf", ":3", "+zset",
    "*6\r\n$1\r\nx\r\n$3\r\ninf\r\n$1\r\ny\r\n$3\r\ninf\r\n$1\r\nz\r\n$3\r\ninf", ":1", ":2",
    "*2\r\n$1\r\nf\r\n$1\r\n0", "*2\r\n$1\r\nf\r\n$1\r\n0", "*2\r\n$1\r\nf\r\n$1\r\n1", ":1", ":3", ":1",
    "*6\r\n$1\r\nm\r\n$1\r\n0\r\n$1\r\nx\r\n$1\r\n1\r\n$1\r\ny\r\n$1\r\n1",
  ]

  Test.eq(got, joined(want))
end

# A score of -0 prints as -0 in a reply made on the spot (ZADD INCR, ZINCRBY,
# ZUNION), but a stored score is 0, as a Redis listpack keeps it.
def test_negative_zero() -> Result[Void]
  got = ask([
    ["ZADD", "n", "INCR", "-0", "m"],
    ["ZSCORE", "n", "m"],
    ["ZINCRBY", "n2", "-0", "m"],
    ["ZADD", "n3", "-0", "m"],
    ["ZRANGE", "n3", "0", "-1", "WITHSCORES"],
    ["ZADD", "n4", "0", "m"],
    ["ZINCRBY", "n4", "-0", "m"],
    ["ZADD", "a", "1", "x"],
    ["ZUNION", "1", "a", "WEIGHTS", "-0", "WITHSCORES"],
    ["ZUNIONSTORE", "d", "1", "a", "WEIGHTS", "-0"],
    ["ZSCORE", "d", "x"],
    ["ZRANGE", "d", "0", "-1", "WITHSCORES"],
    ["ZINTER", "1", "a", "WEIGHTS", "-0", "WITHSCORES"],
    ["ZDIFF", "1", "d", "WITHSCORES"],
    ["ZMSCORE", "d", "x"],
    ["ZRANDMEMBER", "d", "1", "WITHSCORES"],
    ["ZPOPMIN", "d"],
  ])

  want = [
    "$2\r\n-0", "$1\r\n0", "$2\r\n-0", ":1", "*2\r\n$1\r\nm\r\n$1\r\n0", ":1", "$1\r\n0", ":1",
    "*2\r\n$1\r\nx\r\n$2\r\n-0", ":1", "$1\r\n0", "*2\r\n$1\r\nx\r\n$1\r\n0", "*2\r\n$1\r\nx\r\n$2\r\n-0",
    "*2\r\n$1\r\nx\r\n$1\r\n0", "*1\r\n$1\r\n0", "*2\r\n$1\r\nx\r\n$1\r\n0", "*2\r\n$1\r\nx\r\n$1\r\n0",
  ]

  Test.eq(got, joined(want))
end

# ZRANDMEMBER reads the count, then the options, then the key; ZSCAN reads the
# cursor, then the key, then the options.
def test_random_and_scan_errors() -> Result[Void]
  got = ask([
    ["ZADD", "z", "1", "a", "2", "b", "3", "c"],
    ["SET", "s", "x"],
    ["ZRANDMEMBER", "nokey"],
    ["ZRANDMEMBER", "nokey", "5"],
    ["ZRANDMEMBER", "z", "0"],
    ["ZRANDMEMBER", "z", "x"],
    ["ZRANDMEMBER", "z", "5", "foo"],
    ["ZRANDMEMBER", "z", "5", "withscores", "x"],
    ["ZRANDMEMBER", "s"],
    ["ZRANDMEMBER", "s", "x"],
    ["ZRANDMEMBER", "s", "1"],
    ["ZRANDMEMBER", "s", "0"],
    ["ZSCAN", "z", "0", "NOSCORES"],
    ["ZSCAN", "z", "0", "noscores", "MATCH", "b*"],
    ["ZSCAN", "z", "0", "MATCH", "noscores"],
    ["ZSCAN", "z", "0", "COUNT", "0"],
    ["ZSCAN", "z", "x"],
    ["ZSCAN", "nokey", "0"],
    ["ZSCAN", "s", "0"],
    ["ZSCAN", "s", "x"],
    ["ZSCAN", "z", "0", "TYPE", "zset"],
  ])

  want = [
    ":3", "+OK", "$-1", "*0", "*0", NOT_INT, SYNTAX, SYNTAX, WRONGTYPE, NOT_INT, WRONGTYPE, WRONGTYPE, SYNTAX, SYNTAX,
    "*2\r\n$1\r\n0\r\n*0", SYNTAX, "-ERR invalid cursor", "*2\r\n$1\r\n0\r\n*0", WRONGTYPE, "-ERR invalid cursor",
    SYNTAX,
  ]

  Test.eq(got, joined(want))
end

# The lines of a reply that are no length marker.
def names_in(reply: String) -> List[String]
  reply.split("\r\n").select do |line| line != "" and not ["$", "*", ":"].include?(line.slice(0, 1).to_s) end
end

def with_five(requests: List[List[String]]) -> String
  ask([["ZADD", "z", "1", "m0", "2", "m1", "3", "m2", "4", "m3", "5", "m4"]].concat(requests))
end

# ZRANDMEMBER: a count that covers the set gives all of it in order; a smaller
# one that many different members in order; a negative one that many, repeats
# allowed; WITHSCORES pairs each with its score.
def test_zrandmember() -> Result[Void]
  single = ask([["ZADD", "z", "1.5", "a"], ["ZRANDMEMBER", "z"], ["ZRANDMEMBER", "z", "-2", "WITHSCORES"]])
  try Test.eq(single, ":1\r\n$1\r\na\r\n*4\r\n$1\r\na\r\n$3\r\n1.5\r\n$1\r\na\r\n$3\r\n1.5\r\n")
  all = with_five([["ZRANDMEMBER", "z", "9"], ["ZRANDMEMBER", "z", "7", "WITHSCORES"]])
  try Test.eq(names_in(all), ["m0", "m1", "m2", "m3", "m4", "m0", "1", "m1", "2", "m2", "3", "m3", "4", "m4", "5"])
  draws = names_in(with_five((1..10).to_a.map do |_| ["ZRANDMEMBER", "z", "3"] end))
  try Test.eq(draws.size, 30)
  for i in 0...10
    picked = draws.drop(i * 3).take(3)
    try Test.assert(
      picked.sort == picked and picked[0] != picked[1] and picked[1] != picked[2],
      "three different members in order: #{picked}",
    )
  end

  noise = names_in(with_five([["ZRANDMEMBER", "z", "-40"]]))
  Test.assert(noise.size == 40 and noise.all? do |name| name.start_with?("m") end, "forty members of the set")
end

# ZSCAN pages by the hash of the member, as SCAN does: COUNT 1 gives one member
# with its score and the hash of the next as the cursor; MATCH filters.
def test_zscan() -> Result[Void]
  names = ["a", "b", "c"].sort_by do |name| Scan.hash(name.bytes) end
  scores = {"a": "1", "b": "2.5", "c": "-inf"}
  next = "#{Scan.hash(names[1].bytes)}"
  setup = [["ZADD", "z", "1", "a", "2.5", "b", "-inf", "c"]]
  got = ask(
    setup.concat([
      ["ZSCAN", "z", "0", "COUNT", "1"],
      ["ZSCAN", "z", next, "COUNT", "5"],
      ["ZSCAN", "z", "0", "MATCH", "b"],
    ]),
  )

  first = "*2\r\n$#{next.size}\r\n#{next}\r\n*2\r\n#{pair(names[0], scores[names[0]])}"
  rest = "*2\r\n$1\r\n0\r\n*4\r\n#{pair(names[1], scores[names[1]])}#{pair(names[2], scores[names[2]])}"
  Test.eq(got, ":3\r\n#{first}#{rest}*2\r\n$1\r\n0\r\n*2\r\n#{pair("b", "2.5")}")
end

def pair(name: String, value: String) -> String = "$#{name.size}\r\n#{name}\r\n$#{value.size}\r\n#{value}\r\n"
