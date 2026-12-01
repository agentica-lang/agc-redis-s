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
## negative offset names nothing.
def entries(zset: Zset, pick: Pick, reverse: Bool, offset: Int, limit: Int) -> List[Scored]
  return [] if offset < 0

  ordered = in_order(zset, pick, reverse).drop(offset)
  return ordered if limit < 0

  ordered.take(limit)
end

private

# Backwards by member, Redis starts from the last entry at or below the max
# and walks down while the entries stay at or above the min.
def in_order(zset: Zset, pick: Pick, reverse: Bool) -> List[Scored]
  case pick
    Pick.Members(min, max) ->
      return forward(zset, pick, false) if not reverse

      case Lex.last_in(zset.entries, min, max)
        none -> []
        some(last) ->
          count = Lex.run_down(zset.entries, last, min)
          Zsets.between(zset, last - count + 1, last + 1).reverse
      end

    _ -> forward(zset, pick, reverse)
  end
end

def forward(zset: Zset, pick: Pick, reverse: Bool) -> List[Scored]
  run = cut(zset, pick, reverse)
  found = Zsets.between(zset, run.from, run.to)
  return found.reverse if reverse

  found
end
