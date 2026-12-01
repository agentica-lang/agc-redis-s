## ZPOPMIN, ZPOPMAX, ZREMRANGEBYRANK, ZREMRANGEBYSCORE and ZREMRANGEBYLEX
## (Redis 8 t_zset.c genericZpopCommand and zremrangeGenericCommand). The
## arguments are read before the key; the key goes with its last member.

import Args from "../args"
import Errors from "../errors"
import Picks from "pick"
import Ranges from "range"
import Zsets from "../../store/zsets"
import {By} from "range"
import {Call, Command, Outcome, fail, one_key, reply, write, wrong_type} from "../command"
import {Held, Zset} from "../../store/zsets"
import {Pick} from "pick"
import {Reply} from "../../resp/reply"

def commands() -> List[Command]
  [
    Command(name: "zpopmin", arity: -2, handler: &zpopmin, keys: one_key()),
    Command(name: "zpopmax", arity: -2, handler: &zpopmax, keys: one_key()),
    Command(name: "zremrangebyrank", arity: 4, handler: &zremrangebyrank, keys: one_key()),
    Command(name: "zremrangebyscore", arity: 4, handler: &zremrangebyscore, keys: one_key()),
    Command(name: "zremrangebylex", arity: 4, handler: &zremrangebylex, keys: one_key()),
  ]
end

private

def zpopmin(call: Call) -> Outcome = pop(call, false)

def zpopmax(call: Call) -> Outcome = pop(call, true)

# A count of 0 answers an empty array once the key is known to be a sorted set.
def pop(call: Call, highest: Bool) -> Outcome
  return fail(call, Errors.SYNTAX) if call.args.size > 2

  count = 1
  if call.args.size == 2
    case Args.positive(call.args[1], "ERR value is out of range, must be positive")
      error(e) -> return fail(call, e.message)
      ok(asked) -> count = asked
    end
  end

  case Zsets.held(call.keyspace, call.args[0], call.now_ms)
    Held.Foreign -> wrong_type(call)
    Held.Missing -> reply(call, Reply.Array([]))
    Held.Found(zset) ->
      return reply(call, Reply.Array([])) if count == 0

      popped(call, zset, count.clamp(0, Zsets.size(zset)), highest)
  end
end

def popped(call: Call, zset: Zset, count: Int, highest: Bool) -> Outcome
  size = Zsets.size(zset)
  from = 0
  if highest
    from = size - count
  end

  taken = Zsets.between(zset, from, from + count)
  if highest
    taken = taken.reverse
  end

  kept = Zsets.without(zset, from, from + count)
  write(call, Zsets.store(call.keyspace, call.args[0], kept, call.now_ms), Ranges.listed(taken, true))
end

def zremrangebyrank(call: Call) -> Outcome = remove_range(call, By.Rank)

def zremrangebyscore(call: Call) -> Outcome = remove_range(call, By.Score)

def zremrangebylex(call: Call) -> Outcome = remove_range(call, By.Lex)

def remove_range(call: Call, by: By) -> Outcome
  case Ranges.pick_of(by, call.args[1], call.args[2])
    error(e) -> fail(call, e.message)
    ok(pick) ->
      case Zsets.held(call.keyspace, call.args[0], call.now_ms)
        Held.Foreign -> wrong_type(call)
        Held.Missing -> reply(call, Reply.Integer(0))
        Held.Found(zset) -> removed(call, zset, pick)
      end
  end
end

def removed(call: Call, zset: Zset, pick: Pick) -> Outcome
  run = Picks.cut(zset, pick, false)
  gone = run.to - run.from
  return reply(call, Reply.Integer(0)) if gone <= 0

  kept = Zsets.without(zset, run.from, run.to)
  write(call, Zsets.store(call.keyspace, call.args[0], kept, call.now_ms), Reply.Integer(gone))
end
