## The member ranges of ZRANGEBYLEX and the other BYLEX commands (Redis 8
## t_zset.c zslParseLexRange and sdscmplex): `-` is below every member, `+`
## above every one, `[x` takes x and `(x` leaves it out.

import Zsets from "zsets"
import {Scored} from "value"

enum Edge
  Lowest
  Highest
  ## A member and whether the range leaves it out.
  Member(Bytes, Bool)
end

## The edge an argument names, or none (`ERR min or max not valid string range
## item`).
def parse(word: Bytes) -> Optional[Edge]
  return none if word.empty?

  rest = word.slice(1, word.size - 1)
  return case word[0]
    43 -> plus_or_minus(rest, Edge.Highest)
    45 -> plus_or_minus(rest, Edge.Lowest)
    40 -> some(Edge.Member(rest, true))
    91 -> some(Edge.Member(rest, false))
    _ -> none
  end
end

## True when `member` is at or above `min`.
def above_min?(member: Bytes, min: Edge) -> Bool
  case min
    Edge.Lowest -> true
    Edge.Highest -> false
    Edge.Member(text, open) ->
      order = Zsets.compare_bytes(member, text)
      return order > 0 if open

      order >= 0
  end
end

## True when `member` is at or below `max`.
def below_max?(member: Bytes, max: Edge) -> Bool
  case max
    Edge.Lowest -> false
    Edge.Highest -> true
    Edge.Member(text, open) ->
      order = Zsets.compare_bytes(member, text)
      return order < 0 if open

      order <= 0
  end
end

## The position of the first entry in the range (zzlFirstInLexRange): the
## first one at or above `min`, if it is also at or below `max`. A list walk,
## as Redis's listpack does (a set of up to 128 short members), so members of
## different scores answer as there; Redis's skiplist of a bigger set may not.
def first_in(entries: List[Scored], min: Edge, max: Edge) -> Optional[Int]
  return none if not may_hold?(entries, min, max)

  for i in 0...entries.size
    if above_min?(entries[i].member, min)
      return some(i) if below_max?(entries[i].member, max)

      return none
    end
  end

  none
end

## The position of the last entry in the range (zzlLastInLexRange), walking
## back from the end.
def last_in(entries: List[Scored], min: Edge, max: Edge) -> Optional[Int]
  return none if not may_hold?(entries, min, max)

  for back in 0...entries.size
    i = entries.size - 1 - back
    if below_max?(entries[i].member, max)
      return some(i) if above_min?(entries[i].member, min)

      return none
    end
  end

  none
end

## How many entries from `from` on stay at or below `max`.
def run_up(entries: List[Scored], from: Int, max: Edge) -> Int
  count = 0
  while from + count < entries.size and below_max?(entries[from + count].member, max)
    count = count + 1
  end

  count
end

## How many entries from `from` back stay at or above `min`.
def run_down(entries: List[Scored], from: Int, min: Edge) -> Int
  count = 0
  while from - count >= 0 and above_min?(entries[from - count].member, min)
    count = count + 1
  end

  count
end

private

# zzlIsInLexRange: the last entry is at or above `min` and the first at or
# below `max`. (Its test of an empty range changes no answer here.)
def may_hold?(entries: List[Scored], min: Edge, max: Edge) -> Bool
  return false if entries.empty?

  above_min?(entries[entries.size - 1].member, min) and below_max?(entries[0].member, max)
end

def plus_or_minus(rest: Bytes, edge: Edge) -> Optional[Edge]
  return none if not rest.empty?

  some(edge)
end
