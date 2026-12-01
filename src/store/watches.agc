## The versions of watched keys (`Keyspace.watched`). Handlers never see them
## change: the runner registers the keys of WATCH and moves the versions of
## the keys a command changed.

import {Keyspace} from "keyspace"

## `space` with `keys` watched; a key watched before keeps its version.
def registered(space: Keyspace, keys: List[Bytes]) -> Keyspace
  versions = space.watched
  for key in keys
    if not versions.has_key?(key)
      versions = versions.put(key, 0)
    end
  end

  space.with(watched: versions)
end

## `after`, the keyspace a command made from `before`, with the versions of
## `before`: a new one for each watched key of `keys` (none: every key, as
## FLUSHDB and SWAPDB may change any) that is in either keyspace. A key that
## is in neither did not change, as after DEL of a missing key.
def touched(before: Keyspace, after: Keyspace, keys: Optional[List[Bytes]]) -> Keyspace
  return after if before.watched.empty? and after.watched.empty?

  versions = before.watched
  for key in keys.unwrap_or(before.watched.keys)
    if versions.has_key?(key) and (before.entries.has_key?(key) or after.entries.has_key?(key))
      versions = versions.put(key, versions[key] + 1)
    end
  end

  after.with(watched: versions)
end
