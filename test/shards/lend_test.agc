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
  Test.eq(Lend.join(parts), databases)
end

# a, b and c are on three shards of three; `gone` is watched but missing.
def sample() -> Databases
  space = Keyspace.set(Keyspace.Keyspace(), "a".bytes, Value.Str("1".bytes))
  space = Keyspace.set(space, "b".bytes, Value.Str("2".bytes))
  space = Keyspace.expire_at(Keyspace.set(space, "c".bytes, Value.Str("3".bytes)), "c".bytes, 5000)
  space = Watches.registered(space, ["a".bytes, "c".bytes, "gone".bytes])
  space = Watches.touched(space, space, some(["a".bytes, "c".bytes]))
  with_space(fresh(), 1, space)
end
