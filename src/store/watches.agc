## The versions of watched keys (`Keyspace.watched`). Handlers never see them
## change: the runner registers the keys of WATCH and gives a new version to
## the keys a command changed.

import Keyspace from "keyspace"

## The most watched keys a keyspace keeps (`capped`).
WATCH_CAP = 10_000

## `space` with `keys` watched; a key watched before keeps its version.
def registered(space: Keyspace.Keyspace, keys: List[Bytes]) -> Keyspace.Keyspace
  versions = space.watched
  clock = space.watch_clock
  for key in keys
    if not versions.has_key?(key)
      clock += 1
      versions = versions.put(key, clock)
    end
  end

  space.with(watched: versions, watch_clock: clock)
end

## `space`, forgetting the watched keys but `kept` when it has more than
## `cap`: their watchers see a change (EXEC fails once and the client
## retries), and the map of keys nobody watches any more stays small. An entry
## stays until its key is gone, watched or not, so the cap counts those too.
## The clock stays.
def capped(space: Keyspace.Keyspace, kept: List[Bytes], cap: Int = WATCH_CAP) -> Keyspace.Keyspace
  return space if space.watched.size <= cap

  versions: Map[Bytes, Int] = {}
  for key in kept
    case space.watched.get(key)
      none -> nil
      some(version) -> versions = versions.put(key, version)
    end
  end

  space.with(watched: versions)
end

## Whether a command left the watched keys of a keyspace alone: none watched,
## and the clock kept (a handler that builds a new keyspace, as FLUSHDB, loses
## it).
def quiet?(before: Keyspace.Keyspace, after: Keyspace.Keyspace) -> Bool
  before.watched.empty? and after.watched.empty? and before.watch_clock == after.watch_clock
end

## `after`, the keyspace a command made from `before`, with the watched keys
## and the clock of `before`, and a new version for each watched key that
## changed: one of `keys`, the keys the command names (none: any key, for
## FLUSHDB, FLUSHALL and SWAPDB), that is alive on either side, even with the
## same value, as Redis's `touchWatchedKey` and `touchAllWatchedKeysInDb`
## count it. DEL of a missing or expired key changes nothing. A key that is
## gone loses its entry, which its watchers see as a change.
def touched(
  before: Keyspace.Keyspace,
  after: Keyspace.Keyspace,
  keys: Optional[List[Bytes]],
  now_ms: Int,
) -> Keyspace.Keyspace
  versions = before.watched
  clock = before.watch_clock
  for key in keys.unwrap_or(before.watched.keys)
    if versions.has_key?(key) and alive_on_a_side?(before, after, key, now_ms)
      if after.entries.has_key?(key)
        clock += 1
        versions = versions.put(key, clock)
      else
        versions = versions.delete(key)
      end
    end
  end

  after.with(watched: versions, watch_clock: clock)
end

private

def alive_on_a_side?(before: Keyspace.Keyspace, after: Keyspace.Keyspace, key: Bytes, now_ms: Int) -> Bool
  Keyspace.get(before, key, now_ms).some? or Keyspace.get(after, key, now_ms).some?
end
