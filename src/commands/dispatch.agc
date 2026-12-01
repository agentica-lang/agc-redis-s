## Runs one request against the table. Pure: the keyspace, the time and the
## client come in as data, the new keyspace and the replies go out.

import Args from "args"
import {Call, Command, Outcome, fail_bytes, reply_with_session} from "command"
import {Reply} from "../resp/reply"
import {outside} from "../session/session"

## `name` is what the client typed; the lookup ignores its case. `call` holds
## the arguments after the name; `execute` sets `call.name`.
def execute(table: Map[String, Command], name: Bytes, call: Call) -> Outcome
  case lookup(table, name, call.args)
    Lookup.Refused(text) -> refused(call, name, text)
    Lookup.Found(command, key, args) -> command.handler(call.with(name: key, args: args))
  end
end

## A refused EXEC also ends the transaction and forgets the watched keys,
## inside MULTI or not (Redis's `execCommandAbort`).
def refused(call: Call, name: Bytes, text: Bytes) -> Outcome
  return fail_bytes(call, text) if Args.lower(name) != "exec"

  # `text` starts with `ERR `, which the reason leaves out.
  reason = Bytes.concat(["EXECABORT Transaction discarded because of: ".bytes, text.drop(4)])
  reply_with_session(call, Reply.Error(reason), outside(call.session))
end

## The error of a request that no handler would see: an unknown command or
## subcommand, or a wrong count of arguments, as Redis's `processCommand`
## checks before it runs or queues one; none for a request a handler runs.
def refusal(table: Map[String, Command], name: Bytes, args: List[Bytes]) -> Optional[Bytes]
  case lookup(table, name, args)
    Lookup.Refused(text) -> some(text)
    Lookup.Found(_, _, _) -> none
  end
end

private

# Redis cuts the command name and the echoed arguments at 128 bytes
# (processCommand in server.c), so a huge argument is not sent back whole.
SHOWN_BYTES = 128

# The row that runs a request, with the name of its error replies and its
# arguments; or the error text.
enum Lookup
  Refused(Bytes)
  Found(Command, String, List[Bytes])
end

def lookup(table: Map[String, Command], name: Bytes, args: List[Bytes]) -> Lookup
  # Latin-1 maps every byte to a character, so this never fails.
  lower = Args.lower(name)
  # `client|id` is the key of a subcommand, never a command of its own.
  return unknown(name, args) if lower.include?("|")

  case table.get(lower)
    none -> unknown(name, args)
    some(command) -> found(command, table, lower, args)
  end
end

def found(command: Command, table: Map[String, Command], name: String, args: List[Bytes]) -> Lookup
  return wrong_arity(name) if bad_arity?(command.arity, args.size + 1)

  return subcommand(command, table, name, args) if command.container and not args.empty?

  Lookup.Found(command, name, args)
end

# Called with at least one argument. The subcommand's arity counts
# the container name, the subcommand and its arguments, and its error names it
# as `client|id`, as Redis 7.2 does.
def subcommand(container: Command, table: Map[String, Command], name: String, args: List[Bytes]) -> Lookup
  key = "#{name}|#{Args.lower(args[0])}"
  case table.get(key)
    none ->
      Lookup.Refused(
        Bytes.concat([
          "ERR unknown subcommand '".bytes,
          args[0].take(SHOWN_BYTES),
          "'. Try #{container.name.upcase} HELP.".bytes,
        ]),
      )
    some(sub) ->
      return wrong_arity(key) if bad_arity?(sub.arity, args.size + 1)

      Lookup.Found(sub, key, args.drop(1))
  end
end

def wrong_arity(name: String) -> Lookup = Lookup.Refused("ERR wrong number of arguments for '#{name}' command".bytes)

def bad_arity?(arity: Int, count: Int) -> Bool
  return count != arity if arity >= 0

  count < -arity
end

# The error is built from bytes: no decode, so no byte changes on the way.
def unknown(name: Bytes, args: List[Bytes]) -> Lookup
  Lookup.Refused(
    Bytes.concat([
      "ERR unknown command '".bytes,
      name.take(SHOWN_BYTES),
      "', with args beginning with: ".bytes,
      shown_args(args),
    ]),
  )
end

# Each argument as 'arg ', until 128 bytes are shown; the last one is cut to fit.
def shown_args(args: List[Bytes]) -> Bytes
  parts: List[Bytes] = []
  shown = 0
  for arg in args
    break if shown >= SHOWN_BYTES

    part = Bytes.concat(["'".bytes, arg.take(SHOWN_BYTES - shown), "' ".bytes])
    parts = parts.push(part)
    shown += part.size
  end

  Bytes.concat(parts)
end
