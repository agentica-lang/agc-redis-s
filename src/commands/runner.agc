## What the server does with one parsed request, as pure functions. The store
## task and the functional tests both call them, so a test cannot pass while the
## server does something else: the task only keeps the `Store` they return.

import Args from "args"
import Routes from "../shards/route"
import Transactions from "transactions"
import Watches from "../store/watches"
import {Call, Change, Command, Effect, Keys, Outcome} from "command"
import Dispatch from "dispatch"
import {Client, Store} from "engine"
import Generator from "../store/generator"
import {Reply} from "../resp/reply"
import Writer from "../resp/writer"
import {Databases, Size, space_at, with_space} from "../store/databases"
import {outside} from "../session/session"

## The store and the client after the request, the bytes to send, whether to
## close the connection after them, and whether the data changed.
struct Ran
  store: Store
  client: Client
  reply: Bytes
  close: Bool
  changed: Bool = false
end

## `argv` is the name and the arguments as the client sent them. The handler
## sees the keyspace of the selected database; when it wrote, its new keyspace
## goes back to that database, even if the command selects another one.
## `sizes`: the sizes of the databases of every shard, for a request that runs
## on no data (`Route.Sizes`). After MULTI, a request is queued, and EXEC runs
## the queue.
def run(
  table: Map[String, Command],
  store: Store,
  client: Client,
  argv: List[Bytes],
  now_ms: Int,
  sizes: List[Size] = [],
) -> Ran
  return in_transaction(table, store, client, argv, now_ms) if client.session.multi

  run_now(table, store, client, argv, now_ms, sizes)
end

## `run` for the requests of one receive, in order: one reply with all of
## theirs, so the task sends once. A request that closes the connection ends the
## run: the ones behind it do nothing.
def run_all(table: Map[String, Command], store: Store, client: Client, requests: List[List[Bytes]], now_ms: Int) -> Ran
  current = store
  who = client
  replies: List[Bytes] = []
  closing = false
  for argv in requests
    done = run(table, current, who, argv, now_ms)
    current = done.store
    who = done.client
    replies = replies.push(done.reply)
    if done.close
      closing = true
      break
    end
  end

  return Ran(store: current, client: who, reply: replies[0], close: closing) if replies.size == 1

  Ran(store: current, client: who, reply: Bytes.concat(replies), close: closing)
end

private

def run_now(
  table: Map[String, Command],
  store: Store,
  client: Client,
  argv: List[Bytes],
  now_ms: Int,
  sizes: List[Size] = [],
) -> Ran
  first = Generator.advance(store.seed, now_ms)
  session = client.session
  call = Call(
    keyspace: space_at(store.databases, session.db),
    databases: store.databases,
    session: session,
    args: argv.drop(1),
    now_ms: now_ms,
    random: store.seed * Generator.MODULUS + first,
    client_id: client.id,
    clients: client.clients,
    table: table,
    sizes: sizes,
  )

  outcome = Dispatch.execute(table, argv[0], call)
  applied = apply(store, session.db, outcome.change)
  databases = versioned(table, store.databases, applied.databases, session.db, argv, outcome)
  Ran(
    store: applied.with(databases: databases, seed: Generator.advance(first, now_ms)),
    client: client.with(session: outcome.session),
    reply: encoded(outcome.replies),
    close: outcome.effects.include?(Effect.Close),
    changed: changed?(outcome.change) or not outcome.watch.empty?,
  )
end

# Almost every command makes one reply: it is not copied into a concat of one.
def encoded(replies: List[Reply]) -> Bytes
  return Writer.encode(replies[0]) if replies.size == 1

  Writer.encode_all(replies)
end

def changed?(change: Change) -> Bool
  case change
    Change.Nothing -> false
    _ -> true
  end
end

def apply(store: Store, db: Int, change: Change) -> Store
  case change
    Change.Nothing -> store
    Change.Keyspace(keyspace) -> store.with(databases: with_space(store.databases, db, keyspace))
    Change.All(databases) -> store.with(databases: databases)
  end
end

# A request after MULTI: refused (then EXEC fails), run (EXEC and
# `Transactions.RUN_IN_MULTI`), or queued.
def in_transaction(table: Map[String, Command], store: Store, client: Client, argv: List[Bytes], now_ms: Int) -> Ran
  session = client.session
  name = Args.lower(argv[0])
  case Dispatch.refusal(table, argv[0], argv.drop(1))
    some(text) -> return refused(store, client, name, text)
    none -> nil
  end

  return exec(table, store, client, now_ms) if name == "exec"

  return run_now(table, store, client, argv, now_ms) if Transactions.RUN_IN_MULTI.include?(name)

  queued = client.with(session: session.with(queued: session.queued.push(argv)))
  Ran(store: store, client: queued, reply: Writer.encode(Reply.Simple("QUEUED")), close: false)
end

# A refused EXEC ends the transaction at once, as Redis's `execCommandAbort`.
def refused(store: Store, client: Client, name: String, text: Bytes) -> Ran
  session = client.session
  if name == "exec"
    # `text` starts with `ERR `, which the reason leaves out.
    reason = Bytes.concat(["EXECABORT Transaction discarded because of: ".bytes, text.drop(4)])
    return Ran(
      store: store,
      client: client.with(session: outside(session)),
      reply: Writer.encode(Reply.Error(reason)),
      close: false,
    )
  end

  Ran(
    store: store,
    client: client.with(session: session.with(refused: true)),
    reply: Writer.encode(Reply.Error(text)),
    close: false,
  )
end

# The queue in order, its replies in one array; nothing runs when a request was
# refused or a watched key changed. Either way the transaction ends.
def exec(table: Map[String, Command], store: Store, client: Client, now_ms: Int) -> Ran
  session = client.session
  who = client.with(session: outside(session))
  if session.refused
    text = "EXECABORT Transaction discarded because of previous errors.".bytes
    return Ran(store: store, client: who, reply: Writer.encode(Reply.Error(text)), close: false)
  end

  if Transactions.dirty?(store.databases, session.watched, now_ms)
    return Ran(store: store, client: who, reply: Writer.encode(Reply.NilArray), close: false)
  end

  current = store
  replies = ["*#{session.queued.size}\r\n".bytes]
  changed = false
  for argv in session.queued
    done = run_now(table, current, who, argv, now_ms)
    current = done.store
    who = done.client
    replies = replies.push(done.reply)
    changed = changed or done.changed
  end

  Ran(store: current, client: who, reply: Bytes.concat(replies), close: false, changed: changed)
end

# The databases after a request with the watched versions of `before`: the keys
# it changed get new ones, and the keys of WATCH are registered.
def versioned(
  table: Map[String, Command],
  before: Databases,
  after: Databases,
  db: Int,
  argv: List[Bytes],
  outcome: Outcome,
) -> Databases
  databases = after
  case outcome.change
    Change.Nothing -> nil
    Change.Keyspace(_) -> databases = touched(table, before, after, [db], argv)
    Change.All(_) -> databases = touched(table, before, after, (0...before.spaces.size).to_a, argv)
  end

  return databases if outcome.watch.empty?

  with_space(databases, db, Watches.registered(space_at(databases, db), outcome.watch))
end

def touched(
  table: Map[String, Command],
  before: Databases,
  after: Databases,
  dbs: List[Int],
  argv: List[Bytes],
) -> Databases
  # Most writes meet no watched key: they skip the lookup of their keys.
  busy = dbs.select do |db| not (space_at(before, db).watched.empty? and space_at(after, db).watched.empty?) end
  return after if busy.empty?

  databases = after
  keys = changed_keys(table, argv)
  for db in busy
    space = Watches.touched(space_at(before, db), space_at(after, db), keys)
    databases = with_space(databases, db, space)
  end

  databases
end

# The keys a command names (none: it may change any key).
def changed_keys(table: Map[String, Command], argv: List[Bytes]) -> Optional[List[Bytes]]
  case table.get(Args.lower(argv[0]))
    none -> none
    some(command) ->
      case command.keys
        Keys.Whole -> none
        Keys.Sizes -> none
        _ -> some(Routes.keys_of(command.keys, argv))
      end
  end
end
