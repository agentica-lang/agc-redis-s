## Reading and writing the sorted set at a key (Redis 8 t_zset.c), over the
## `Ranked` of store/value.agc: `scores` maps a member to its score, `entries`
## lists them in order of score, then of member bytes. A score costs one `Map`
## step; a rank, a count by score and the place of an insert cost a binary
## search. An insert or a removal copies the list (O(n)), as a Redis listpack
## does for a small set (Redis moves to a skiplist past 128 entries); a command
## that changes or removes many members rebuilds the list once instead. A sorted
## set is never empty: storing an empty one deletes the key.

import Keyspace from "keyspace"
import Score from "score"
import {Span} from "score"
import {Scored, Value} from "value"

struct Zset
  scores: Map[Bytes, Float]
  entries: List[Scored]
end

## What a key holds, as a sorted set command sees it.
enum Held
  Missing
  Found(Zset)
  ## A live key of another type: the command answers WRONGTYPE.
  Foreign
end

def held(keyspace: Keyspace.Keyspace, key: Bytes, now_ms: Int) -> Held
  case Keyspace.get(keyspace, key, now_ms)
    none -> Held.Missing
    some(value) ->
      case value
        Value.Ranked(scores, entries) -> Held.Found(Zset(scores: scores, entries: entries))
        _ -> Held.Foreign
      end
  end
end

## The keyspace with `zset` at the key. A live key keeps its deadline; an empty
## sorted set removes the key.
def store(keyspace: Keyspace.Keyspace, key: Bytes, zset: Zset, now_ms: Int) -> Keyspace.Keyspace
  return Keyspace.delete(keyspace, key) if zset.entries.empty?

  Keyspace.put(keyspace, key, Value.Ranked(zset.scores, zset.entries), now_ms)
end

## The keyspace with `zset` as a new value at the key, whatever it held and
## whatever deadline it had (setKey, which the STORE commands use); an empty
## sorted set removes the key.
def replace(keyspace: Keyspace.Keyspace, key: Bytes, zset: Zset) -> Keyspace.Keyspace
  return Keyspace.delete(keyspace, key) if zset.entries.empty?

  scores = zset.scores.keys.reduce(zset.scores) do |all, member| all.put(member, settled(all.get(member, 0.0))) end
  entries = zset.entries.map do |entry| Scored(score: settled(entry.score), member: entry.member) end
  Keyspace.set(keyspace, key, Value.Ranked(scores, entries))
end

## The scores of the keys as inputs of ZUNION, ZINTER and ZDIFF: a sorted set,
## a set (each member scores 1) or nothing for a missing key; none when a live
## key holds another type.
def sources(keyspace: Keyspace.Keyspace, keys: List[Bytes], now_ms: Int) -> Optional[List[Map[Bytes, Float]]]
  found: List[Map[Bytes, Float]] = []
  for key in keys
    case Keyspace.get(keyspace, key, now_ms)
      none -> found = found.push({})
      some(value) ->
        case value
          Value.Ranked(scores, _) -> found = found.push(scores)
          Value.Members(index, _) ->
            found = found.push(index.keys.reduce({}) do |all, member| all.put(member, 1.0) end)
          _ -> return none
        end
    end
  end

  some(found)
end

## The sorted set of the pairs, each member once, as they are (-0 stays):
## what ZUNION answers. `replace` stores it.
def from_scores(scores: Map[Bytes, Float]) -> Zset = Zset(scores: scores, entries: sorted(scores))

def empty() -> Zset = Zset(scores: {}, entries: [])

def size(zset: Zset) -> Int = zset.entries.size

def score(zset: Zset, member: Bytes) -> Optional[Float] = zset.scores.get(member)

## The sorted set with `member` at `score`, added or moved. A score of -0 is
## stored as 0, as a Redis listpack stores it.
def put(zset: Zset, member: Bytes, given: Float) -> Zset
  score = settled(given)
  case zset.scores.get(member)
    some(old) ->
      return zset if old == score

      moved = remove(zset, member)
      insert(moved, member, score)
    none -> insert(zset, member, score)
  end
end

## The sorted set with every pair set, the last one of a member winning. Many
## changes sort the whole list once; a few insert one at a time.
def put_all(zset: Zset, pairs: List[Scored]) -> Zset
  return pairs.reduce(zset) do |set, pair| put(set, pair.member, pair.score) end if pairs.size * 8 <= size(zset)

  scores = pairs.reduce(zset.scores) do |all, pair| all.put(pair.member, settled(pair.score)) end
  Zset(scores: scores, entries: sorted(scores))
end

## The sorted set without `member`.
def remove(zset: Zset, member: Bytes) -> Zset
  case zset.scores.get(member)
    none -> zset
    some(old) ->
      at = place(zset.entries, old, member)
      entries = zset.entries.take(at).concat(zset.entries.drop(at + 1))
      Zset(scores: zset.scores.delete(member), entries: entries)
  end
end

## The sorted set without any of `members`. Many removals filter the list
## once; a few remove one at a time.
def remove_all(zset: Zset, members: List[Bytes]) -> Zset
  return members.reduce(zset) do |set, member| remove(set, member) end if members.size * 8 <= size(zset)

  scores = members.reduce(zset.scores) do |all, member| all.delete(member) end
  Zset(scores: scores, entries: zset.entries.select do |entry| scores.has_key?(entry.member) end)
end

## The rank of a member from the lowest score, 0 first.
def rank(zset: Zset, member: Bytes) -> Optional[Int]
  case zset.scores.get(member)
    none -> none
    some(found) -> some(place(zset.entries, found, member))
  end
end

## How many entries have a score in the span.
def count(zset: Zset, span: Span) -> Int = (last_in(zset, span) - first_in(zset, span)).clamp(0, size(zset))

## The position of the first entry at or above the bottom of the span.
def first_in(zset: Zset, span: Span) -> Int
  first_where(zset.entries) do |entry| Score.above_min?(span, entry.score) end
end

## The position after the last entry at or below the top of the span.
def last_in(zset: Zset, span: Span) -> Int
  first_where(zset.entries) do |entry| not Score.below_max?(span, entry.score) end
end

## The entries from position `from` up to, not including, `to`.
def between(zset: Zset, from: Int, to: Int) -> List[Scored] = zset.entries.drop(from).take(to - from)

## The sorted set without the entries from position `from` up to, not
## including, `to`.
def without(zset: Zset, from: Int, to: Int) -> Zset
  gone = between(zset, from, to)
  scores = gone.reduce(zset.scores) do |all, entry| all.delete(entry.member) end
  Zset(scores: scores, entries: zset.entries.take(from).concat(zset.entries.drop(to)))
end

## The order of two entries: by score, then by member bytes.
def before?(score: Float, member: Bytes, other_score: Float, other_member: Bytes) -> Bool
  return score < other_score if score != other_score

  compare_bytes(member, other_member) < 0
end

## -1, 0 or 1 as `memcmp` of the common length, then the shorter first.
def compare_bytes(a: Bytes, b: Bytes) -> Int
  common = a.size.clamp(0, b.size)
  for i in 0...common
    return -1 if a[i] < b[i]
    return 1 if a[i] > b[i]
  end

  return -1 if a.size < b.size
  return 1 if a.size > b.size

  0
end

private

def settled(score: Float) -> Float
  return 0.0 if score == 0.0

  score
end

def insert(zset: Zset, member: Bytes, score: Float) -> Zset
  at = first_where(zset.entries) do |entry| before?(score, member, entry.score, entry.member) end
  entries = zset.entries.take(at).push(Scored(score: score, member: member)).concat(zset.entries.drop(at))
  Zset(scores: zset.scores.put(member, score), entries: entries)
end

# The position of an entry that is in the list.
def place(entries: List[Scored], score: Float, member: Bytes) -> Int
  first_where(entries) do |entry| not before?(entry.score, entry.member, score, member) end
end

# The first position whose entry passes `test`, which is false and then true
# along the list; the size when none passes.
def first_where(entries: List[Scored], test: Fn[Scored, Bool]) -> Int
  low = 0
  high = entries.size
  while low < high
    middle = (low + high) / 2
    if test.call(entries[middle])
      high = middle
    else
      low = middle + 1
    end
  end

  low
end

# The entries of `scores` in order: sorted by member, then by score with a
# stable sort, so equal scores keep the member order. Latin-1 keeps byte order.
def sorted(scores: Map[Bytes, Float]) -> List[Scored]
  entries = scores.keys.map do |member| Scored(score: scores.get(member, 0.0), member: member) end
  by_member = entries.sort_by do |entry| entry.member.decode("latin-1").unwrap! end
  by_member.sort_by do |entry| entry.score end
end
