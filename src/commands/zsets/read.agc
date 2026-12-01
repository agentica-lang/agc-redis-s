## ZSCORE, ZMSCORE, ZCARD, ZCOUNT, ZLEXCOUNT, ZRANK and ZREVRANK (Redis 8
## t_zset.c). A missing key answers as an empty sorted set. ZCOUNT and
## ZLEXCOUNT read their bounds before they look at the key, so a bad bound wins
## over WRONGTYPE.

import Args from "../args"
import Errors from "../errors"
import Lex from "../../store/lex"
import {Call, Command, Outcome, fail, one_key, reply, wrong_arity, wrong_type} from "../command"
import {Reply} from "../../resp/reply"
import Score from "../../store/score"
import Zsets from "../../store/zsets"
import {Held, Zset} from "../../store/zsets"

def commands() -> List[Command]
  [
    Command(name: "zscore", arity: 3, handler: &zscore, keys: one_key()),
    Command(name: "zmscore", arity: -3, handler: &zmscore, keys: one_key()),
    Command(name: "zcard", arity: 2, handler: &zcard, keys: one_key()),
    Command(name: "zcount", arity: 4, handler: &zcount, keys: one_key()),
    Command(name: "zlexcount", arity: 4, handler: &zlexcount, keys: one_key()),
    Command(name: "zrank", arity: -3, handler: &zrank, keys: one_key()),
    Command(name: "zrevrank", arity: -3, handler: &zrevrank, keys: one_key()),
  ]
end

private

def zscore(call: Call) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.NilBulk)
    Held.Found(zset) -> reply(call, score_reply(zset, call.args[1]))
  end
end

def zmscore(call: Call) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Array(call.args.drop(1).map do |_| Reply.NilBulk end))
    Held.Found(zset) -> reply(call, Reply.Array(call.args.drop(1).map do |member| score_reply(zset, member) end))
  end
end

def zcard(call: Call) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Integer(0))
    Held.Found(zset) -> reply(call, Reply.Integer(Zsets.size(zset)))
  end
end

def zcount(call: Call) -> Outcome
  case Score.span(call.args[1], call.args[2])
    none -> fail(call, "ERR min or max is not a float")
    some(span) ->
      case Zsets.held(call.keyspace, call.args[0], call.now_ms)
        Held.Foreign -> wrong_type(call)
        Held.Missing -> reply(call, Reply.Integer(0))
        Held.Found(zset) -> reply(call, Reply.Integer(Zsets.count(zset, span)))
      end
  end
end

# From the first member in range, the members that stay at or below the max
# (zsetLexCount on a listpack).
def zlexcount(call: Call) -> Outcome
  min = Lex.parse(call.args[1])
  max = Lex.parse(call.args[2])
  return fail(call, "ERR min or max not valid string range item") if min.none? or max.none?

  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Integer(0))
    Held.Found(zset) ->
      case Lex.first_in(zset.entries, min.unwrap!, max.unwrap!)
        none -> reply(call, Reply.Integer(0))
        some(first) -> reply(call, Reply.Integer(Lex.run_up(zset.entries, first, max.unwrap!)))
      end
  end
end

def zrank(call: Call) -> Outcome = ranked(call, false)

def zrevrank(call: Call) -> Outcome = ranked(call, true)

# zrankGenericCommand: one more argument may be WITHSCORE, which answers the
# rank and the score, or a nil array when there is none.
def ranked(call: Call, reverse: Bool) -> Outcome
  return wrong_arity(call) if call.args.size > 3

  with_score = call.args.size == 3
  return fail(call, Errors.SYNTAX) if with_score and Args.lower(call.args[2]) != "withscore"

  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, nothing(with_score))
    Held.Found(zset) ->
      case Zsets.rank(zset, call.args[1])
        none -> reply(call, nothing(with_score))
        some(rank) ->
          place = rank
          if reverse
            place = Zsets.size(zset) - 1 - rank
          end

          return reply(call, Reply.Integer(place)) if not with_score

          reply(call, Reply.Array([Reply.Integer(place), score_reply(zset, call.args[1])]))
      end
  end
end

def nothing(with_score: Bool) -> Reply
  return Reply.NilArray if with_score

  Reply.NilBulk
end

def score_reply(zset: Zset, member: Bytes) -> Reply
  case Zsets.score(zset, member)
    none -> Reply.NilBulk
    some(score) -> Reply.Bulk(Score.text(score))
  end
end
