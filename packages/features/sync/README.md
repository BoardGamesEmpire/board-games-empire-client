# sync_queue

The sync queue's delivery: one sender for every queued op, the drain that runs
it (#121), and the screen where a stuck op is retried or discarded (#190).

The directory is `features/sync`, but the package is `sync_queue`: `sync` is a
Dart contextual keyword.

## Which writes are queued, and when they are sent

One rule for every write (#45):

- **A change to the user's own data that the app shows before the server
  confirms it** is written locally and queued in one transaction, then sent at
  once with `sendNow` (`SendQueuedOpNow` in `package:interfaces/sync.dart`).
  The repository that queues it returns the queue entry's id and the op; the
  caller sends them. Nothing is queued and left for the drain to find: nothing
  wakes the drain on an enqueue. There is no connectivity check first. A send
  that can't reach the server leaves the op queued, and the drain retries it.
  The household create, the event create, the collection add, edit and removal,
  and the add and removal of a copy (#1134) work this way.
- **A change whose outcome is the server's to decide, or that reaches other
  people**, goes to the server directly and is never queued: invites, a
  member's approval, an RSVP or poll vote, admin settings, a game import. It
  fails visibly when the server can't be reached.

An immediate send of an op for a collection entry waits where the drain would
hold it back: behind an earlier op for the same entry that isn't exhausted,
or, for an op that names the entry by id, behind an entry add for an entry the
server hasn't confirmed, or, for a copy's removal, behind the op that makes the
copy (#1134), or while another op of the entry, earlier or later, holds a live
claim (#677). It is left queued and uncounted, and the drain sends the entry's
ops in order (see below). `CollectionOpOrder` in `models` has the rules about
adds, which both senders read, and the collection repository's merge with them.
The claim enforces the claim rule, so both senders get it.
The send reads the op back as the queue holds it, since an earlier add's
acknowledgement may have moved it to the server's id.

## The sender

`SyncOperationSenderImpl` is the one path a queued op takes to the server. A
write's immediate send and the drain both call it, so the rules below apply to
both the same way. It claims the entry, sends the op through the
remote that owns it, and records what happened:

- **Delivered**: the server's answer is reconciled through the repository that
  owns the row, and the entry is completed in the same transaction. A household
  create goes out keyed by its `localId`, so a retry after a lost response
  returns the first household (#131). A removal the server reports as already
  done is settled locally, tombstone and entry together, and one it refuses for
  a date the user never gave is sent again without it. A copy add or removal
  (#1134) is answered with the copy alone, so the entry is read again and that
  read is reconciled; the two requests are one attempt. A copy add goes out
  keyed too, so a retry after a lost response or a failed re-read adds no second
  copy. A removal of a copy the server no longer holds, and either op on an
  entry that is gone by its re-read, are settled the same way. A removal the
  server answers with its entry not found is read back too: the server says
  that of an entry the user may not change, and the removal is then refused. An
  entry add goes out keyed as well, by the id of the copy it made here, and the
  copy its answer lists under that key is the one it made there. With none
  listed under it, a removal queued against its copy is completed unsent, so it
  never takes a copy another device added. A game whose entry the server hasn't
  confirmed is removed by a removal of each of its copies, for the same reason.
- **Refused as it stands** (a permanent or not-found answer that isn't a
  success): the entry is **parked**. It is kept with its error, its rows stay
  dirty, and nothing sends it again until someone retries or discards it by
  hand (see Stuck ops below).
- **Processed and failed** (a 5xx, a retryable 409), answered with a success
  this device couldn't read, or the client faulted: counted against the
  entry's retries.
- **Never processed** (no response, 408, 429, a proxy's answer) or refused
  for the session (401): handed back uncounted.

`SyncFailure` in `interfaces` names each kind of failure and says whether it
counts and whether a drain stops on it.

## The drain

`SyncQueueDrain` sends what the queue holds, in queue order:

- It stops a pass on any failure that isn't about the op itself, so a server
  that is down costs one request per pass. A 401 also asks the auth layer
  whether the session still stands.
- One collection entry's ops go out in order. An op that names its entry by id
  waits behind an entry add that isn't acknowledged yet, since that is a local
  id the server has never seen. A copy's removal waits behind the op that makes
  the copy for the same reason, a stuck one included; behind a copy add it waits
  alone, and the entry's other ops go on, all but a re-add of the game (#1134).
  An op is also held, left queued and
  uncounted, while another op of its entry, earlier or later, holds a live
  claim (#677); the claim enforces that, as it does for an immediate send.
- A counted failure waits out a cooldown that grows with the retry count: one
  minute, ten, an hour, then six.

It runs once when a user session activates, and again whenever the session's
`SessionRehydrator` runs a pass (connectivity edge, app resume, entering the
household list) and the drain has something to send. Nothing wakes it on an
enqueue.

A drain's first pass, and then at most one pass an hour, also deletes completed
entries older than a day. They are kept that long so a late acknowledgement of
an op delivered twice still finds its place.

## Stuck ops

An op the server refused, or one that ran out of retries, is **stuck**: no pass
sends it, and nothing drops it (#190). `SyncRecovery` is the way out:

- **Retry** puts it back as new, with no cooldown, and sends it through the
  session's drain, on native and web alike. The drain holds a collection op
  behind an earlier op for its entry and sends it once that op is done. A
  retry the server refuses again says so.
- **Discard** deletes it and undoes what it did on this device, through the
  repository that owns its rows, then refreshes that cache. The repository
  checks that the op is still stuck in the statement that deletes it, so an op
  another tab retried meanwhile is left alone. A discarded add
  for an entry the server never saw deletes the entry, along with the ops
  queued behind it. A discarded copy add deletes its copy, along with a removal
  queued for it, and a discarded copy removal brings its copy back (#1134). A
  discarded household create deletes the household.

`StuckSyncOpsScreen` lists them in plain words, never with the error the queue
recorded, and asks before a discard, naming the change again. A copy's add has a
second line, where the copy came from or else the first line of its note, so
that several of one game can be told apart (#1134). That is the owner's own
text: it goes on the screen, and into no log. `StuckSyncOpsNotice` leads to the
screen from the home screen while anything is stuck.

## Composition

- `SyncSenderInstaller` registers the sender. Both platforms run it, after
  `UserSessionScopeInstaller`.
- `SyncQueueDrainInstaller` starts the drain. Both platforms run it, after
  the sender. On web each pass runs under a Web Lock named for the server and
  the user (`bge.sync_drain.<serverId>.<userId>`), so one tab at a time
  drains each server database and user. A pass waits up to 30 s for the lock,
  then runs without it (see `SyncQueueDrain`). On `unsafeIndexedDb` (Chrome on
  Android) the lock can't make a claim atomic: each tab works on its own copy
  of the database, read when it opened, and writes it back over the others',
  so no tab sees another's claim. Where the browser has Web Locks, the web
  storage installer therefore lets one tab at a time open the database on
  that mode, and a second tab fails bootstrap with the in-use screen (#686).
  Without Web Locks, with two tabs open, an op can be delivered twice, one
  entry's ops can reach the server out of order, and a row can be left marked
  clean that disagrees with the server. The creates carry `clientRequestId`,
  as both collection adds do, which covers the double delivery only. A browser
  without Web Locks (a plain-http origin) drains without the lock and logs one
  warning, and a pass whose lock request fails before it is granted runs
  without it and warns (#447).

The class docs carry the rest.
