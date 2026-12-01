## ZRANGE (by rank, BYSCORE or BYLEX, REV, LIMIT, WITHSCORES) and its older
## forms ZREVRANGE, ZRANGEBYSCORE, ZREVRANGEBYSCORE, ZRANGEBYLEX and
## ZREVRANGEBYLEX (Redis 8 t_zset.c zrangeGenericCommand). The options are read
## first, then the range, then the key: a missing key is an empty array.

import Args from "../args"
import Errors from "../errors"
import Integer from "../../resp/integer"
import Lex from "../../store/lex"
import Picks from "pick"
import Score from "../../store/score"
import Zsets from "../../store/zsets"
import {Call, Command, Outcome, fail, one_key, reply, wrong_type} from "../command"
import {Held} from "../../store/zsets"
import {Pick} from "pick"
import {Reply} from "../../resp/reply"
import {Scored} from "../../store/value"

## What a range is by: `Auto` until ZRANGE's BYSCORE or BYLEX picks one.
enum By
  Auto
  Rank
  Score
  Lex
end

## The options after the range.
struct Ask
  by: By
  reverse: Bool = false
  ## ZRANGE takes REV; the older forms have their direction in their name.
  may_reverse: Bool = false
  with_scores: Bool = false
  offset: Int = 0
  limit: Int = -1
end

def commands() -> List[Command]
  [
    Command(name: "zrange", arity: -4, handler: &zrange, keys: one_key()),
    Command(name: "zrevrange", arity: -4, handler: &zrevrange, keys: one_key()),
    Command(name: "zrangebyscore", arity: -4, handler: &zrangebyscore, keys: one_key()),
    Command(name: "zrevrangebyscore", arity: -4, handler: &zrevrangebyscore, keys: one_key()),
    Command(name: "zrangebylex", arity: -4, handler: &zrangebylex, keys: one_key()),
    Command(name: "zrevrangebylex", arity: -4, handler: &zrevrangebylex, keys: one_key()),
  ]
end

## The pick of a range command's two bound arguments, or the error text.
def pick_of(by: By, low: Bytes, high: Bytes) -> Result[Pick]
  case by
    By.Score ->
      case Score.span(low, high)
        none -> error("ERR min or max is not a float")
        some(span) -> ok(Pick.Scores(span))
      end

    By.Lex ->
      min = Lex.parse(low)
      max = Lex.parse(high)
      return error("ERR min or max not valid string range item") if min.none? or max.none?

      ok(Pick.Members(min.unwrap!, max.unwrap!))
    _ ->
      start = Integer.parse(low)
      stop = Integer.parse(high)
      return error(Errors.NOT_INT) if start.none? or stop.none?

      ok(Pick.Ranks(start.unwrap!, stop.unwrap!))
  end
end

## The reply of entries: the members, each followed by its score when asked.
def listed(entries: List[Scored], with_scores: Bool) -> Reply
  return Reply.Array(entries.map do |entry| Reply.Bulk(entry.member) end) if not with_scores

  Reply.Array(entries.flat_map do |entry| [Reply.Bulk(entry.member), Reply.Bulk(Score.text(entry.score))] end)
end

private

def zrange(call: Call) -> Outcome = ranged(call, Ask(by: By.Auto, may_reverse: true))

def zrevrange(call: Call) -> Outcome = ranged(call, Ask(by: By.Rank, reverse: true))

def zrangebyscore(call: Call) -> Outcome = ranged(call, Ask(by: By.Score))

def zrevrangebyscore(call: Call) -> Outcome = ranged(call, Ask(by: By.Score, reverse: true))

def zrangebylex(call: Call) -> Outcome = ranged(call, Ask(by: By.Lex))

def zrevrangebylex(call: Call) -> Outcome = ranged(call, Ask(by: By.Lex, reverse: true))

def ranged(call: Call, start: Ask) -> Outcome
  case options(call.args.drop(3), start)
    error(e) -> fail(call, e.message)
    ok(read) ->
      ask = read
      if ask.by == By.Auto
        ask = ask.with(by: By.Rank)
      end

      if ask.by == By.Rank and (ask.offset != 0 or ask.limit != -1)
        return fail(call, "ERR syntax error, LIMIT is only supported in combination with either BYSCORE or BYLEX")
      end

      if ask.by == By.Lex and ask.with_scores
        return fail(call, "ERR syntax error, WITHSCORES not supported in combination with BYLEX")
      end

      # A reverse range by score or member is written max first.
      low = call.args[1]
      high = call.args[2]
      if ask.reverse and ask.by != By.Rank
        low = call.args[2]
        high = call.args[1]
      end

      case pick_of(ask.by, low, high)
        error(e) -> fail(call, e.message)
        ok(pick) -> answer(call, ask, pick)
      end
  end
end

def answer(call: Call, ask: Ask, pick: Pick) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Array([]))
    Held.Found(zset) ->
      found = Picks.entries(zset, pick, ask.reverse, ask.offset, ask.limit)
      reply(call, listed(found, ask.with_scores))
  end
end

# WITHSCORES, LIMIT offset count, and for ZRANGE one REV and one of BYSCORE or
# BYLEX; anything else is a syntax error.
def options(words: List[Bytes], start: Ask) -> Result[Ask]
  ask = start
  at = 0
  while at < words.size
    word = Args.lower(words[at])
    if word == "withscores"
      ask = ask.with(with_scores: true)
    elsif word == "limit" and at + 2 < words.size
      offset = Integer.parse(words[at + 1])
      limit = Integer.parse(words[at + 2])
      return error(Errors.NOT_INT) if offset.none? or limit.none?

      ask = ask.with(offset: offset.unwrap!, limit: limit.unwrap!)
      at = at + 2
    elsif word == "rev" and ask.may_reverse
      ask = ask.with(reverse: true, may_reverse: false)
    elsif word == "byscore" and ask.by == By.Auto
      ask = ask.with(by: By.Score)
    elsif word == "bylex" and ask.by == By.Auto
      ask = ask.with(by: By.Lex)
    else
      return error(Errors.SYNTAX)
    end

    at = at + 1
  end

  ok(ask)
end
