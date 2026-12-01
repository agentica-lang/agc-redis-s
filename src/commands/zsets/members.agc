## ZADD, ZINCRBY and ZREM (Redis 8 t_zset.c zaddGenericCommand, zsetAdd and
## zremCommand). ZADD reads its options, then every score, before it looks at
## the key, so a bad score wins over WRONGTYPE.

import Args from "../args"
import Errors from "../errors"
import {Call, Command, Outcome, fail, one_key, reply, write, wrong_type} from "../command"
import {Reply} from "../../resp/reply"
import Score from "../../store/score"
import Zsets from "../../store/zsets"
import {Held, Zset} from "../../store/zsets"
import {Scored} from "../../store/value"

NAN_SCORE = "ERR resulting score is not a number (NaN)"

def commands() -> List[Command]
  [
    Command(name: "zadd", arity: -4, handler: &zadd, keys: one_key()),
    Command(name: "zincrby", arity: 4, handler: &zincrby, keys: one_key()),
    Command(name: "zrem", arity: -3, handler: &zrem, keys: one_key()),
  ]
end

private

struct Flags
  nx: Bool = false
  xx: Bool = false
  gt: Bool = false
  lt: Bool = false
  ch: Bool = false
  incr: Bool = false
end

# What the pairs did: the pairs to store, the counts of the reply and the last
# score (the reply of INCR).
struct Tally
  changes: List[Scored] = []
  added: Int = 0
  updated: Int = 0
  processed: Int = 0
  last: Float = 0.0
  nan: Bool = false
end

def zadd(call: Call) -> Outcome
  at = 1
  flags = Flags()
  while at < call.args.size and flag?(call.args[at])
    flags = with_flag(flags, Args.lower(call.args[at]))
    at = at + 1
  end

  rest = call.args.drop(at)
  return fail(call, Errors.SYNTAX) if rest.empty? or rest.size % 2 == 1
  return fail(call, "ERR XX and NX options at the same time are not compatible") if flags.nx and flags.xx
  if (flags.gt and flags.nx) or (flags.lt and flags.nx) or (flags.gt and flags.lt)
    return fail(call, "ERR GT, LT, and/or NX options at the same time are not compatible")
  end

  return fail(call, "ERR INCR option supports a single increment-element pair") if flags.incr and rest.size > 2

  pairs: List[Scored] = []
  for pair in rest.each_slice(2)
    case Score.parse(pair[0])
      none -> return fail(call, Errors.NOT_FLOAT)
      some(score) -> pairs = pairs.push(Scored(score: score, member: pair[1]))
    end
  end

  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing ->
      return answer(call, flags, Tally()) if flags.xx

      apply(call, flags, Zsets.empty(), pairs)
    Held.Found(zset) -> apply(call, flags, zset, pairs)
  end
end

# ZADD key INCR increment member, with no other option.
def zincrby(call: Call) -> Outcome
  case Score.parse(call.args[1])
    none -> fail(call, Errors.NOT_FLOAT)
    some(score) ->
      pairs = [Scored(score: score, member: call.args[2])]
      case Zsets.held(call.keyspace, call.args[0], call.now_ms)
        Held.Foreign -> wrong_type(call)
        Held.Missing -> apply(call, Flags(incr: true), Zsets.empty(), pairs)
        Held.Found(zset) -> apply(call, Flags(incr: true), zset, pairs)
      end
  end
end

# zsetAdd for each pair in turn, on the scores the earlier pairs left.
def apply(call: Call, flags: Flags, zset: Zset, pairs: List[Scored]) -> Outcome
  scores = zset.scores
  tally = Tally()
  for pair in pairs
    before = tally.changes.size
    tally = step(flags, scores.get(pair.member), pair, tally)
    return fail(call, NAN_SCORE) if tally.nan

    if tally.changes.size > before
      scores = scores.put(pair.member, tally.changes[before].score)
    end
  end

  return answer(call, flags, tally) if tally.changes.empty?

  stored = Zsets.store(call.keyspace, call.args[0], Zsets.put_all(zset, tally.changes), call.now_ms)
  write(call, stored, reply_of(flags, tally))
end

def step(flags: Flags, current: Optional[Float], pair: Scored, tally: Tally) -> Tally
  case current
    none ->
      return tally if flags.xx

      changes = tally.changes.push(pair)
      tally.with(changes: changes, added: tally.added + 1, processed: tally.processed + 1, last: pair.score)
    some(old) ->
      return tally if flags.nx

      score = pair.score
      if flags.incr
        score = old + score
      end

      return tally.with(nan: true) if Score.nan?(score)
      return tally if (flags.lt and score >= old) or (flags.gt and score <= old)

      counted = tally.with(processed: tally.processed + 1, last: score)
      return counted if score == old

      moved = Scored(score: score, member: pair.member)
      counted.with(changes: counted.changes.push(moved), updated: counted.updated + 1)
  end
end

def answer(call: Call, flags: Flags, tally: Tally) -> Outcome = reply(call, reply_of(flags, tally))

def reply_of(flags: Flags, tally: Tally) -> Reply
  if flags.incr
    return Reply.NilBulk if tally.processed == 0

    return Reply.Bulk(Score.text(tally.last))
  end

  return Reply.Integer(tally.added + tally.updated) if flags.ch

  Reply.Integer(tally.added)
end

def flag?(word: Bytes) -> Bool = ["nx", "xx", "gt", "lt", "ch", "incr"].include?(Args.lower(word))

def with_flag(flags: Flags, name: String) -> Flags
  return case name
    "nx" -> flags.with(nx: true)
    "xx" -> flags.with(xx: true)
    "gt" -> flags.with(gt: true)
    "lt" -> flags.with(lt: true)
    "ch" -> flags.with(ch: true)
    _ -> flags.with(incr: true)
  end
end

# The key goes with its last member.
def zrem(call: Call) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Integer(0))
    Held.Found(old) ->
      kept = call.args.drop(1).reduce(old) do |zset, member| Zsets.remove(zset, member) end
      removed = Zsets.size(old) - Zsets.size(kept)
      return reply(call, Reply.Integer(0)) if removed == 0

      write(call, Zsets.store(call.keyspace, call.args[0], kept, call.now_ms), Reply.Integer(removed))
  end
end
