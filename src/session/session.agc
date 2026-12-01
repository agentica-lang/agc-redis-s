## What one client carries between its commands: the selected database, what
## it told about itself, and its transaction. It is an input of a handler
## (`Call.session`) and an output (`Outcome.session`); the connection keeps it.

## A key that `WATCH` saw: its version in the keyspace then
## (`Keyspace.watched`), and whether it was there and alive.
struct Watch
  db: Int
  key: Bytes
  version: Int
  alive: Bool
end

struct Session
  ## Index of the selected database.
  db: Int = 0
  ## `none` when never set, or set to the empty text, as Redis does.
  name: Optional[Bytes] = none
  lib_name: Optional[Bytes] = none
  lib_ver: Optional[Bytes] = none
  ## Between MULTI and EXEC or DISCARD: the requests are queued, not run.
  multi: Bool = false
  queued: List[List[Bytes]] = []
  ## A request was refused while queuing, so EXEC runs none.
  refused: Bool = false
  watched: List[Watch] = []
end

## The session after EXEC or DISCARD: no transaction and no watched key.
def outside(session: Session) -> Session = session.with(multi: false, queued: [], refused: false, watched: [])
