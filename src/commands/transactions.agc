## Transactions: MULTI, EXEC, DISCARD, WATCH and UNWATCH. The handlers only
## change the session; the runner queues the requests after MULTI and runs
## them at EXEC (`Runner.run`), as the queue needs the whole table. Checked
## against Redis 7.2 multi.c.

import Keyspace from "../store/keyspace"
import Watches from "../store/watches"
import {Call, Command, Keys, Outcome, all_keys, fail, reply_watching, reply_with_session} from "command"
import {Databases, space_at} from "../store/databases"
import {Reply} from "../resp/reply"
import {Watch, outside} from "../session/session"

## The commands that run in a transaction instead of being queued; EXEC is
## the runner's.
RUN_IN_MULTI = ["exec", "discard", "multi", "watch", "quit"]

def commands() -> List[Command]
  [
    Command(name: "multi", arity: 1, handler: &multi, keys: Keys.None),
    Command(name: "exec", arity: 1, handler: &exec, keys: Keys.None),
    Command(name: "discard", arity: 1, handler: &discard, keys: Keys.None),
    Command(name: "watch", arity: -2, handler: &watch, keys: all_keys()),
    Command(name: "unwatch", arity: 1, handler: &unwatch, keys: Keys.None),
  ]
end

## Whether a watched key changed since WATCH, or expired since then.
def dirty?(databases: Databases, watched: List[Watch], now_ms: Int) -> Bool
  for seen in watched
    space = space_at(databases, seen.db)
    return true if space.watched.get(seen.key, 0) != seen.version

    return true if seen.alive and Keyspace.get(space, seen.key, now_ms).none?
  end

  false
end

private

def multi(call: Call) -> Outcome
  return fail(call, "ERR MULTI calls can not be nested") if call.session.multi

  reply_with_session(call, Reply.Simple("OK"), call.session.with(multi: true))
end

# Only outside a transaction: inside one, the runner runs EXEC.
def exec(call: Call) -> Outcome = fail(call, "ERR EXEC without MULTI")

def discard(call: Call) -> Outcome
  return fail(call, "ERR DISCARD without MULTI") if not call.session.multi

  reply_with_session(call, Reply.Simple("OK"), outside(call.session))
end

def watch(call: Call) -> Outcome
  return fail(call, "ERR WATCH inside MULTI is not allowed") if call.session.multi

  # The runner registers the keys after this, the same way: pure, so the
  # versions are the ones read here.
  db = call.session.db
  registered = Watches.registered(call.keyspace, call.args)
  watched = call.session.watched
  for key in call.args
    if not watched.any? { |seen| seen.db == db and seen.key == key }
      alive = Keyspace.get(call.keyspace, key, call.now_ms).some?
      watched = watched.push(Watch(db: db, key: key, version: registered.watched[key], alive: alive))
    end
  end

  reply_watching(call, Reply.Simple("OK"), call.session.with(watched: watched), call.args)
end

def unwatch(call: Call) -> Outcome = reply_with_session(call, Reply.Simple("OK"), call.session.with(watched: []))
