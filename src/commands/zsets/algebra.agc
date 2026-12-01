## ZUNION, ZINTER, ZDIFF and their STORE forms (Redis 8 t_zset.c
## zunionInterDiffGenericCommand). numkeys is read first, then every key is
## type-checked in order (a set counts, each member scoring 1), then the
## options: WEIGHTS and AGGREGATE (not for ZDIFF), WITHSCORES (not for a STORE
## form). A STORE form replaces the destination whatever it held and drops its
## deadline; an empty result deletes it.

import Args from "../args"
import Errors from "../errors"
import Integer from "../../resp/integer"
import Ranges from "range"
import Score from "../../store/score"
import Zsets from "../../store/zsets"
import {Call, Command, Keys, Outcome, fail, reply, write, wrong_type} from "../command"
import {Reply} from "../../resp/reply"

def commands() -> List[Command]
  [
    Command(name: "zunion", arity: -3, handler: &zunion, keys: Keys.Counted(1)),
    Command(name: "zinter", arity: -3, handler: &zinter, keys: Keys.Counted(1)),
    Command(name: "zdiff", arity: -3, handler: &zdiff, keys: Keys.Counted(1)),
    # No `keys`: `Keys` cannot name a destination and counted keys, so a STORE
    # form locks every shard.
    Command(name: "zunionstore", arity: -4, handler: &zunionstore),
    Command(name: "zinterstore", arity: -4, handler: &zinterstore),
    Command(name: "zdiffstore", arity: -4, handler: &zdiffstore),
  ]
end

private

enum Op
  Union
  Inter
  Diff
end

enum Aggregate
  Sum
  Min
  Max
end

struct Options
  weights: List[Float]
  aggregate: Aggregate = Aggregate.Sum
  with_scores: Bool = false
end

def zunion(call: Call) -> Outcome = combined(call, Op.Union, false)

def zinter(call: Call) -> Outcome = combined(call, Op.Inter, false)

def zdiff(call: Call) -> Outcome = combined(call, Op.Diff, false)

def zunionstore(call: Call) -> Outcome = combined(call, Op.Union, true)

def zinterstore(call: Call) -> Outcome = combined(call, Op.Inter, true)

def zdiffstore(call: Call) -> Outcome = combined(call, Op.Diff, true)

def combined(call: Call, op: Op, store: Bool) -> Outcome
  at = 0
  if store
    at = 1
  end

  case Integer.parse(call.args[at])
    none -> fail(call, Errors.NOT_INT)
    some(count) ->
      return fail(call, "ERR at least 1 input key is needed for '#{call.name}' command") if count < 1
      return fail(call, Errors.SYNTAX) if count > call.args.size - at - 1

      keys = call.args.drop(at + 1).take(count)
      case Zsets.sources(call.keyspace, keys, call.now_ms)
        none -> wrong_type(call)
        some(sources) ->
          case options(call.args.drop(at + 1 + count), count, op, store)
            error(e) -> fail(call, e.message)
            ok(read) -> answer(call, store, read, result(op, sources, read))
          end
      end
  end
end

def answer(call: Call, store: Bool, options: Options, scores: Map[Bytes, Float]) -> Outcome
  zset = Zsets.from_scores(scores)
  return reply(call, Ranges.listed(zset.entries, options.with_scores)) if not store

  write(call, Zsets.replace(call.keyspace, call.args[0], zset), Reply.Integer(Zsets.size(zset)))
end

def options(words: List[Bytes], count: Int, op: Op, store: Bool) -> Result[Options]
  found = Options(weights: List.repeat(1.0, count))
  at = 0
  while at < words.size
    word = Args.lower(words[at])
    left = words.size - at
    if op != Op.Diff and word == "weights" and left >= count + 1
      weights: List[Float] = []
      for text in words.drop(at + 1).take(count)
        case Score.parse(text)
          none -> return error("ERR weight value is not a float")
          some(weight) -> weights = weights.push(weight)
        end
      end

      found = found.with(weights: weights)
      at = at + 1 + count
    elsif op != Op.Diff and word == "aggregate" and left >= 2
      found = found.with(aggregate: try aggregate_of(Args.lower(words[at + 1])))
      at = at + 2
    elsif not store and word == "withscores"
      found = found.with(with_scores: true)
      at = at + 1
    else
      return error(Errors.SYNTAX)
    end
  end

  ok(found)
end

def aggregate_of(word: String) -> Result[Aggregate]
  return case word
    "sum" -> ok(Aggregate.Sum)
    "min" -> ok(Aggregate.Min)
    "max" -> ok(Aggregate.Max)
    _ -> error(Errors.SYNTAX)
  end
end

def result(op: Op, sources: List[Map[Bytes, Float]], options: Options) -> Map[Bytes, Float]
  case op
    Op.Union -> union(sources, options)
    Op.Inter -> inter(sources, options)
    Op.Diff -> diff(sources)
  end
end

# From the smallest source up, each adds its weighted scores to what the
# earlier ones left.
def union(sources: List[Map[Bytes, Float]], options: Options) -> Map[Bytes, Float]
  total: Map[Bytes, Float] = {}
  for i in by_size(sources)
    for member in sources[i].keys
      value = weighted(sources[i].get(member, 0.0), options.weights[i])
      case total.get(member)
        none -> total = total.put(member, value)
        some(old) -> total = total.put(member, aggregated(options.aggregate, old, value))
      end
    end
  end

  total
end

# Redis sorts the sources by size and walks the smallest; the others are
# summed in that order, and only the first weighted score turns NaN into 0 (a
# NaN later makes a sum 0 and leaves a MIN or MAX as it was).
def inter(sources: List[Map[Bytes, Float]], options: Options) -> Map[Bytes, Float]
  order = by_size(sources)
  smallest = sources[order[0]]
  total: Map[Bytes, Float] = {}
  for member in smallest.keys
    value = weighted(smallest.get(member, 0.0), options.weights[order[0]])
    present = true
    for i in order.drop(1)
      case sources[i].get(member)
        none ->
          present = false
          break
        some(score) -> value = aggregated(options.aggregate, value, score * options.weights[i])
      end
    end

    if present
      total = total.put(member, value)
    end
  end

  total
end

# The positions of the sources, smallest first, as Redis sorts them for ZUNION
# and ZINTER (its qsort promises no order for equal sizes; glibc keeps the
# given one, as this does).
def by_size(sources: List[Map[Bytes, Float]]) -> List[Int] = (0...sources.size).to_a.sort_by do |i| sources[i].size end

def diff(sources: List[Map[Bytes, Float]]) -> Map[Bytes, Float]
  others = sources.drop(1)
  first = sources[0]
  kept: Map[Bytes, Float] = {}
  for member in first.keys
    if not others.any? do |scores| scores.has_key?(member) end
      kept = kept.put(member, first.get(member, 0.0))
    end
  end

  kept
end

# A weight times a score; inf times 0 is NaN, which counts as 0.
def weighted(score: Float, weight: Float) -> Float
  value = score * weight
  return 0.0 if Score.nan?(value)

  value
end

def aggregated(aggregate: Aggregate, old: Float, value: Float) -> Float
  case aggregate
    Aggregate.Sum ->
      sum = old + value
      return 0.0 if Score.nan?(sum)

      sum
    Aggregate.Min ->
      return value if value < old

      old
    Aggregate.Max ->
      return value if value > old

      old
  end
end
