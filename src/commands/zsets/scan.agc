## ZSCAN (Redis 8 t_zset.c zscanCommand, db.c scanGenericCommand), as SSCAN:
## each page sorts the member names by their hash, O(n log n) per call, and
## lists each member with its score.

import Errors from "../errors"
import Scan from "../scan"
import Score from "../../store/score"
import ScanPages from "../../store/scan"
import Zsets from "../../store/zsets"
import {Call, Command, Outcome, fail, one_key, reply, wrong_type} from "../command"
import {Held, Zset} from "../../store/zsets"
import {Reply} from "../../resp/reply"

def commands() -> List[Command] = [Command(name: "zscan", arity: -3, handler: &zscan, keys: one_key())]

private

# ZSCAN key cursor [MATCH pattern] [COUNT n]: the cursor is read first, then
# the key, then the options. A member that stays for the whole scan is in
# exactly one page.
def zscan(call: Call) -> Outcome
  case Scan.cursor_of(call.args[1])
    none -> fail(call, Errors.INVALID_CURSOR)
    some(cursor) ->
      case Zsets.held(call.keyspace, call.args[0], call.now_ms)
        Held.Foreign -> wrong_type(call)
        Held.Missing -> reply(call, page_reply(0, []))
        Held.Found(zset) -> scan_members(call, zset, cursor)
      end
  end
end

def scan_members(call: Call, zset: Zset, cursor: Int) -> Outcome
  case Scan.read_options(call.args.drop(2), false)
    error(e) -> fail(call, e.message)
    ok(options) ->
      page = ScanPages.page(zset.scores.keys, cursor, options.count)
      items: List[Reply] = []
      listed = page.keys.select do |name| Scan.matches?(options, name) end
      for member in listed
        items = items.push(Reply.Bulk(member)).push(Reply.Bulk(Score.text(zset.scores.get(member, 0.0))))
      end

      reply(call, page_reply(page.next, items))
  end
end

def page_reply(next: Int, items: List[Reply]) -> Reply = Reply.Array([Reply.Bulk("#{next}".bytes), Reply.Array(items)])
