import Keyspace from "../../src/store/keyspace"
import Lend from "../../src/shards/lend"
import Watches from "../../src/store/watches"
import {Databases, fresh, space_at, with_space} from "../../src/store/databases"
import {Value} from "../../src/store/value"

# What a shard lends and takes back unchanged, and the parts of the shards
# joined, are the databases they came from: values, deadlines and watched
# versions.
def test_lent_and_split_data_comes_back_whole() -> Result[Void]
  databases = sample()
  keys = ["a".bytes, "b".bytes, "gone".bytes]
  back = Lend.give_back(databases, keys, Lend.take(databases, keys))
  try Test.eq(back, databases)
  parts = (0...3).to_a.map do |at| Lend.part_of(databases, at, 3) end
  try Test.eq(Lend.join(parts), databases)
  # A key that the joined data stopped watching is not watched after either.
  lent = Lend.take(databases, keys)
  space = space_at(lent, 1)
  dropped = with_space(lent, 1, space.with(watched: space.watched.delete("a".bytes)))
  back_dropped = Lend.give_back(databases, keys, dropped)
  try Test.eq(space_at(back_dropped, 1).watched.has_key?("a".bytes), false)
  Test.eq(space_at(back_dropped, 1).watch_clock, space_at(databases, 1).watch_clock)
end

# a, b and c are on three shards of three; `gone` is watched but missing.
def sample() -> Databases
  space = Keyspace.set(Keyspace.Keyspace(), "a".bytes, Value.Str("1".bytes))
  space = Keyspace.set(space, "b".bytes, Value.Str("2".bytes))
  space = Keyspace.expire_at(Keyspace.set(space, "c".bytes, Value.Str("3".bytes)), "c".bytes, 5000)
  space = Watches.registered(space, ["a".bytes, "c".bytes, "gone".bytes])
  space = Watches.touched(space, space, some(["a".bytes, "c".bytes]), 0)
  with_space(fresh(), 1, space)
end

# Over the cap a shard forgets the watched keys, but the ones it takes back;
# the clock stays.
def test_a_shard_forgets_watched_keys_over_the_cap() -> Result[Void]
  watched = space_at(sample(), 1)
  try Test.eq(Watches.capped(watched, [], 3).watched.size, 3)
  space = Watches.capped(watched, [], 2)
  try Test.eq(space.watched.size, 0)
  try Test.eq(space.watch_clock, 5)
  many = ["k1".bytes, "k2".bytes, "k3".bytes]
  lent = with_space(fresh(), 1, Watches.registered(Keyspace.Keyspace(), many))
  kept = Lend.give_back(fresh(), many, lent, 3)
  try Test.eq(space_at(kept, 1).watched.size, 3)
  # Over the cap, the keys given back stay watched; the others go.
  old = with_space(fresh(), 1, Watches.registered(Keyspace.Keyspace(), ["o1".bytes, "o2".bytes]))
  forgot = space_at(Lend.give_back(old, many, lent, 4), 1)
  try Test.eq(Set.new(forgot.watched.keys), Set.new(many))
  Test.eq(forgot.watched["k1".bytes], space_at(lent, 1).watched["k1".bytes])
end
