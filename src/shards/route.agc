## Where a request runs when the keys are split across shards.

import Args from "../commands/args"
import Slot from "slot"
import {Command, Keys, keys_of} from "../commands/command"
import {Session} from "../session/session"

## Where one request runs.
enum Route
  ## On no data, at the connection: no key, or a request that fails before it
  ## reads one (unknown name, no key given).
  Local
  ## On the one shard that owns all its keys.
  One(Int)
  ## On these keys of these shards (ascending), lent together.
  Many(List[Int], List[Bytes])
  ## On the sizes of every shard's databases, added up, at the connection.
  Sizes
  ## On every key of every shard.
  Everything
end

## The route of `argv` (the name, then the arguments) among `count` shards,
## for a client with `session`. After MULTI a request is only queued, at the
## connection, and EXEC runs where the keys of its queue and of WATCH are.
## WATCH and EXEC change the session, which a request keeps only when it runs
## at the connection: they never take `Route.One`, whose requests a connection
## sends to the shard.
def route(table: Map[String, Command], session: Session, argv: List[Bytes], count: Int) -> Route
  name = Args.lower(argv[0])
  return queued(table, session, name, argv.size, count) if session.multi

  case table.get(name)
    none -> Route.Local
    some(command) ->
      return alone(by_keys(command.keys, argv, count), argv.drop(1)) if name == "watch"

      by_keys(command.keys, argv, count)
  end
end

private

# An EXEC with arguments is refused before it reads a key.
def queued(table: Map[String, Command], session: Session, name: String, words: Int, count: Int) -> Route
  return Route.Local if name != "exec" or words != 1 or session.refused

  keys = session.watched.map do |seen| seen.key end
  for argv in session.queued
    case table.get(Args.lower(argv[0]))
      none -> nil
      some(command) ->
        case command.keys
          Keys.Whole -> return Route.Everything
          # DBSIZE in the queue counts the lent data: all of it.
          Keys.Sizes -> return Route.Everything
          _ -> keys = keys.concat(keys_of(command.keys, argv))
        end
    end
  end

  alone(by_shards(keys, count), keys)
end

# `route`, with `Route.One` as a lend from that one shard.
def alone(route: Route, keys: List[Bytes]) -> Route
  case route
    Route.One(id) -> Route.Many([id], Set.new(keys).to_a)
    _ -> route
  end
end

def by_keys(keys: Keys, argv: List[Bytes], count: Int) -> Route
  case keys
    Keys.None -> Route.Local
    Keys.Sizes -> sized(count)
    Keys.Whole -> whole(count)
    _ -> by_shards(keys_of(keys, argv), count)
  end
end

def sized(count: Int) -> Route
  return Route.One(0) if count == 1

  Route.Sizes
end

def whole(count: Int) -> Route
  return Route.One(0) if count == 1

  Route.Everything
end

def by_shards(keys: List[Bytes], count: Int) -> Route
  return Route.Local if keys.empty?

  first = Slot.shard_of(keys[0], count)
  shards = [first]
  for key in keys.drop(1)
    shard = Slot.shard_of(key, count)
    if not shards.include?(shard)
      shards = shards.push(shard)
    end
  end

  return Route.One(first) if shards.size == 1

  Route.Many(shards.sort, Set.new(keys).to_a)
end
