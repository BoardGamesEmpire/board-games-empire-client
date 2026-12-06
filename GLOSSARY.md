# Board Games Empire — Client

The Flutter client for self-hosted BGE servers. This glossary defines the terms the
domain uses, so the same word means the same thing in code, issues and conversation.

Glossary only. Architecture lives in `docs/ROADMAP.md`. Decisions live on their issues,
or as ADRs in `docs/adr/` when they bind beyond one issue (see `docs/agents/domain.md`).

## Language

### Households

**Household**:
A named group of users who share games with each other. Owned by the user who created
it. Membership is explicit — there is no implicit or inherited household.
_Avoid_: Group, family, house, team

**Household Member**:
The record binding one user to one household, carrying their role and their
game-sharing preference. A user is a member or they are not; there is no partial or
pending membership outside an invitation.
_Avoid_: Participant, user (unqualified, in a household context)

**Household Role**:
A member's authority within one household — owner, admin, member or guest. Distinct
from a user's authority on the **server**, which is unrelated and does not confer
household authority.
_Avoid_: Permission, rank, access level

**Owner**:
The single member with ultimate authority over a household. Set at creation and
changed only by explicit transfer.
_Avoid_: Creator, admin

**Membership gate**:
The rule that a household's content is visible only to its members. A caller who
names a household they are not a member of receives the same answer as one naming a
household that does not exist.
_Avoid_: Auth check, permission check, filter

**Game pool**:
The set of games a household's members share with each other. A collection entry is in
it when its owner has **collection sharing** on for that household and has not made it
an **excluded game** there. A collection entry's reach plays no part: a game only its
owner can see is still in it.
_Avoid_: Pool (on its own), household pool, household collection, household library,
household inventory, shared games

**Collection sharing**:
A member's choice to put their games into a household's **game pool**. It is on by
default, and single games can be held back as **excluded games**. It works apart from
reach: a shared game is in the game pool even when its collection entry reaches only the
owner. The field is `collectionSharing`.
_Avoid_: Show all games

**Games pool**:
The games an event's attendees have offered to bring to it, each one copy from the
offering attendee's own **collection**. It belongs to one event, not to a household,
and is unrelated to a household's **game pool**: a game joins it only by being offered,
and leaves when its attendee takes the offer back. Nominations for the event are made
from it. The code calls it the pool and its rows offered games. On the event's screen it is
the Games tab's **Pool** sub-tab, where the Games tab above it says which pool (#945).
_Avoid_: Pool (unqualified, in an event context, except as that sub-tab's label), event
collection, event library

**Lineup**:
The games an event has settled on playing: its own, which hold for every date, and each
date's. Each is one copy from the **games pool**, played as a primary game or a filler.
A game joins it when its nomination passes or is approved, or when a host adds it
directly. On the event's screen it is the Games tab's **Lineup** sub-tab (#519).
_Avoid_: suggested games, scheduled games, confirmed games, event games

**Excluded game**:
A single collection entry its owner has withheld from one specific household while
otherwise sharing with it.
_Avoid_: Hidden game, private game

### Collections and games

**Collection**:
The games one user owns, personally. Always belongs to exactly one user — a household
has a **game pool**, never a collection.
_Avoid_: Library, inventory, shelf

**Collection entry**:
One game in a user's collection, on one platform and in one medium, with its copies. Keyed
by platform game and medium, not by game alone: the same title owned physically and
digitally, or on Tabletop and on Steam, is two entries.
_Avoid_: Item, game (unqualified, when the ownership record is meant)

**Copy**:
One physical or digital copy of a game in a collection entry, with its own acquisition,
condition, edition and removal. A game sold and bought again is two copies.
_Avoid_: Item, unit, instance

**Acquisition**:
When, where from and for how much a user got a copy. Its date is known as well as the
user knows it: a year, a month or a day.
_Avoid_: Purchase, for a gift or trade

**Removal**:
Recording that a user no longer owns a copy, with its date and optionally a reason such
as sold or traded. A removal is a copy's: an entry is removed with its last owned copy,
and gets its history back if the user adds the game again.
_Avoid_: Delete, tombstone, resurrection

**Taken back**:
A copy or rating change the user says never happened. It counts as neither owned nor
removed, and can be restored. Not a game taken back from an event's **games pool**: that
offer was made, and is over.
_Avoid_: Deleted, or retracted, in prose. Code names it `retractedAt`.

**Visibility**:
Who may see a thing beyond its owner. Six levels, widening: private, household,
friends, friends-of-friends, friends-of-households, public
(`packages/core/models/lib/src/domain/common/visibility.dart`).
Visibility is a *ceiling*, not a guarantee: household visibility still yields to the
owner's sharing preference and to exclusions.
_Avoid_: Privacy, sharing setting, permissions

**Recently added**:
The newest games a caller can see on the server, in the order `GET /games?sort=newest`
returns them, including hand-made and private ones.
_Avoid_: Recently imported, Import activity

**Game image**:
The picture that represents a game: its cover, or box art. The server picks it, as the
backend's glossary says: an attached cover image wins over a platform's own picture,
which wins over the DataGateway's. On native the client keeps each one it draws on the
device, per server, for the users who fetched it (#449). Code names it `GameImage…`.
_Avoid_: default image (say cover)

### Sync

**Tombstone**:
A record marked deleted but retained, because deletion must survive a sync and because
re-adding the same thing restores its history rather than starting over.
_Avoid_: Soft delete (as a noun), archived, trashed

**Local-only**:
A record this device created that the server has not yet acknowledged. It is real to
its creator and invisible to everyone else until it syncs.
_Avoid_: Unsaved, draft, pending

**Dirty**:
A record with local changes the server has not yet accepted.
_Avoid_: Modified, stale, out of date

**Waiting**:
A change saved on this device that the app will still send on its own: a local-only
or dirty record with no stuck change. Offline is the usual case; online, a change
waits only while the server's errors make it back off.
_Avoid_: Pending, syncing, in flight

**Couldn't sync**:
A change the server refused, or whose attempts ran out, so it will not send on its
own. It stays until the user retries or discards it, and wins over waiting.
_Avoid_: Failed, error, conflict

### Reach

**Reach**:
How far past its owner something reaches: only me, friends, friends of friends,
extended network, everyone.
_Avoid_: Visibility, audience

**Extended network**:
A user's accepted friends and everyone up to three friendship steps from them,
unless a block stands between them.
_Avoid_: third degree, network on its own

### Analytics

**Analytics Event**:
A "user did X" fact from the closed catalog, carrying only typed values: numbers,
booleans, enum tokens and opaque ids, never free text. Distinct from a log record or a
feedback report.
_Avoid_: Tracking event, telemetry (for this)

**Analytics Catalog**:
The fixed set of analytics events the client can record. An event outside it cannot be
expressed.
_Avoid_: Event list, schema

### Servers

**Server**:
One self-hosted BGE instance a user has connected to. Each carries its own identity,
users, households and games; nothing is shared between servers, including a user's
account.
_Avoid_: Instance, host, backend, tenant

**Active server**:
The one server the user is currently working in. Other connected servers remain
connected but inactive.
_Avoid_: Current server, selected server

**Server link**:
A `bge://server/…` link into one server's resources. It names that server, so opening
it can mean looking the server up and switching to it first.
_Avoid_: Deep link, when the kind matters

**App link**:
A link to a page of the app itself, such as `bge://settings`. It names no server, so it
opens with no lookup or switch, and only at a location the app declares. A web cold
load is one too. Not Android's App Links, which are verified `https` links, nor the
`app_links` package that receives both kinds.
_Avoid_: Settings link, server-less link

### API keys

**API key**:
A credential a user creates so that a program can act as them. It can do only what
both its owner and its key scopes allow, and it stops working while its owner is
banned.
_Avoid_: token, delegation

**Key scope**:
The permissions one API key is limited to. A key with no scopes can do nothing that
needs a permission.
_Avoid_: key permission

**Risk level**:
How dangerous a permission is to hand over: low, medium, high or critical. It decides
how prominently the permission is shown when consent is asked, and whether consent
must be given again when the level rises.
_Avoid_: severity, sensitivity

### Notifications

**Notification**:
A message inside the app to one user about something that concerns them, such as an
invite, an RSVP, a nomination's outcome or a finished import, which they mark as read.
It stays on the Notifications page once read, so the user can go back to it. A kind the
client doesn't know yet still shows there, in the server's words and opening what the
server says it's about where the client can, or as a plain row when the server sends
neither. Email and push delivery are planned.
_Avoid_: alert, notice; notification for a webhook delivery; inbox (that is the invite
inbox at `/invites`)
