## ZRANDMEMBER (Redis 8 t_zset.c zrandmemberCommand and
## zrandmemberWithCountCommand), as HRANDFIELD: a positive count picks distinct
## members, a negative one may repeat them. Each call costs O(n); a negative
## count costs O(count).

import Args from "../args"
import Errors from "../errors"
import Generator from "../../store/generator"
import Integer from "../../resp/integer"
import Score from "../../store/score"
import Zsets from "../../store/zsets"
import {Call, Command, Outcome, fail, one_key, reply, wrong_type} from "../command"
import {Held, Zset} from "../../store/zsets"
import {Reply} from "../../resp/reply"

def commands() -> List[Command] = [Command(name: "zrandmember", arity: -2, handler: &zrandmember, keys: one_key())]

private

# ZRANDMEMBER key [count [WITHSCORES]]. The count is read first, then the
# options, then the key.
def zrandmember(call: Call) -> Outcome
  return random_one(call) if call.args.size == 1

  case Integer.parse(call.args[1])
    none -> fail(call, Errors.NOT_INT)
    some(count) ->
      return fail(call, Errors.LONG_RANGE) if count == Integer.INT_MIN

      if call.args.size > 3 or (call.args.size == 3 and Args.lower(call.args[2]) != "withscores")
        return fail(call, Errors.SYNTAX)
      end

      if call.args.size == 3 and (count < -Integer.INT_MAX / 2 or count > Integer.INT_MAX / 2)
        return fail(call, "ERR value is out of range")
      end

      random_many(call, count, call.args.size == 3)
  end
end

def random_one(call: Call) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.NilBulk)
    Held.Found(zset) ->
      at = Generator.repeating(Zsets.size(zset), 1, call.random)[0]
      reply(call, Reply.Bulk(zset.entries[at].member))
  end
end

def random_many(call: Call, count: Int, with_scores: Bool) -> Outcome
  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Array([]))
    Held.Found(zset) ->
      return reply(call, Reply.Array([])) if count == 0

      return fail(call, Errors.OUTPUT_LIMIT) if count < -max_count(with_scores)

      reply(call, Reply.Array(items_at(zset, Generator.picks(Zsets.size(zset), count, call.random), with_scores)))
  end
end

# The most a negative count may ask: with WITHSCORES each pick is two items.
def max_count(with_scores: Bool) -> Int
  return Args.MAX_ITEMS / 2 if with_scores

  Args.MAX_ITEMS
end

def items_at(zset: Zset, positions: List[Int], with_scores: Bool) -> List[Reply]
  items: List[Reply] = []
  for at in positions
    entry = zset.entries[at]
    items = items.push(Reply.Bulk(entry.member))
    if with_scores
      items = items.push(Reply.Bulk(Score.text(entry.score)))
    end
  end

  items
end
