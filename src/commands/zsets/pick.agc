## Which entries a range command names: by rank, by score or by member
## (Redis 8 t_zset.c genericZrangebyrankCommand, genericZrangebyscoreCommand,
## genericZrangebylexCommand and zremrangeGenericCommand).

import Lex from "../../store/lex"
import Zsets from "../../store/zsets"
import {Edge} from "../../store/lex"
import {Span} from "../../store/score"
import {Scored} from "../../store/value"
import {Zset} from "../../store/zsets"

enum Pick
  ## A start and a stop rank; negative ones count from the end.
  Ranks(Int, Int)
  Scores(Span)
  ## The min and the max member.
  Members(Edge, Edge)
end

## A run of positions: from `from` up to, not including, `to`.
struct Cut
  from: Int
  to: Int
end

## The positions a pick names, lowest first. Ranks count from the end when
## `reverse` (ZREVRANGE): rank 0 is the last entry.
def cut(zset: Zset, pick: Pick, reverse: Bool) -> Cut
  size = Zsets.size(zset)
  case pick
    Pick.Ranks(start, stop) ->
      first = start
      last = stop
      if first < 0
        first = first + size
      end

      if last < 0
        last = last + size
      end

      if first < 0
        first = 0
      end

      return Cut(from: 0, to: 0) if first > last or first >= size

      last = last.clamp(0, size - 1)
      return Cut(from: size - 1 - last, to: size - first) if reverse

      Cut(from: first, to: last + 1)
    Pick.Scores(span) ->
      from = Zsets.first_in(zset, span)
      Cut(from: from, to: Zsets.last_in(zset, span).clamp(from, size))
    Pick.Members(min, max) ->
      case Lex.first_in(zset.entries, min, max)
        none -> Cut(from: 0, to: 0)
        some(from) -> Cut(from: from, to: from + Lex.run_up(zset.entries, from, max))
      end
  end
end

## The entries of a range command in reply order: highest first when
## `reverse`, then `offset` skipped and at most `limit` (all when negative). A
## negative offset names nothing. A range by rank has no LIMIT (ZRANGE refuses
## one but `LIMIT n -1`, whose offset Redis ignores).
def entries(zset: Zset, pick: Pick, reverse: Bool, offset: Int, limit: Int) -> List[Scored]
  case pick
    Pick.Ranks(_, _) -> return in_order(zset, pick, reverse)
    _ -> return [] if offset < 0
  end

  found = case pick
    Pick.Members(min, max) -> walked(zset, min, max, reverse, offset)
    _ -> in_order(zset, pick, reverse).drop(offset)
  end

  return found if limit < 0

  found.take(limit)
end

private

# By member, Redis steps `offset` entries from the first one in range (the last
# one when `reverse`) without looking at them, then takes entries while they
# stay at or below the max (at or above the min). With members of different
# scores the skipped ones may be out of range; this walks the same way.
def walked(zset: Zset, min: Edge, max: Edge, reverse: Bool, offset: Int) -> List[Scored]
  size = Zsets.size(zset)
  if not reverse
    case Lex.first_in(zset.entries, min, max)
      none -> return []
      some(first) ->
        start = first + offset
        return [] if start >= size

        return Zsets.between(zset, start, start + Lex.run_up(zset.entries, start, max))
    end
  end

  case Lex.last_in(zset.entries, min, max)
    none -> []
    some(last) ->
      start = last - offset
      return [] if start < 0

      count = Lex.run_down(zset.entries, start, min)
      Zsets.between(zset, start - count + 1, start + 1).reverse
  end
end

def in_order(zset: Zset, pick: Pick, reverse: Bool) -> List[Scored]
  run = cut(zset, pick, reverse)
  found = Zsets.between(zset, run.from, run.to)
  return found.reverse if reverse

  found
end
