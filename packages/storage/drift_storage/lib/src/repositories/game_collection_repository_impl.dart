import 'dart:math' as math;

import 'package:cuid2/cuid2.dart';
import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:drift_storage/src/repositories/collection_copies_dao.dart';
import 'package:drift_storage/src/repositories/collection_replay.dart';
import 'package:drift_storage/src/repositories/collection_server_copy.dart';
import 'package:drift_storage/src/repositories/excluded_games_dao.dart';
import 'package:drift_storage/src/repositories/expansion_links_codec.dart';
import 'package:drift_storage/src/repositories/game_cache_access.dart';
import 'package:drift_storage/src/repositories/queued_discard.dart';
import 'package:drift_storage/src/repositories/watch_disposal.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:models/domain.dart';

/// The ops still queued for an entry, as [GameCollectionRepositoryImpl]
/// places them against an acknowledged op.
typedef _Behind = ({
  /// The acknowledged op, when the queue still holds it and it targets the
  /// entry.
  SyncQueueEntry? acknowledged,

  /// Every op for the entry besides it that is not yet completed, in queue
  /// order: the ones queued before it and the ones queued after.
  List<SyncQueueEntry> outstanding,

  /// The ops to replay over the server's answer, in queue order: the ones
  /// of [outstanding] queued after the acknowledged op.
  List<SyncQueueEntry> later,
});

/// What a write that looks up no queued op goes by.
const _Behind _nothingQueued = (
  acknowledged: null,
  outstanding: [],
  later: [],
);

/// What a discard leaves of the entry row it undoes an op on, where the row
/// recorded no copy of the server's to go back to (#548).
typedef _Undone = ({int quantity, DateTime? deletedAt, bool isLocalOnly});

/// Offline-first implementation of [GameCollectionRepository] backed by
/// the per-server [ServerDatabase] plus a [SyncQueueRepository] for
/// outbound mutations.
///
/// ## ID generation
///
/// Fresh local rows get a `cuid2` id. This matches the backend's id
/// format — the backend uses cuid2 explicitly — so a row's id would be
/// the same string from local creation through to the server cache *if
/// the backend honoured a client-supplied id*. It doesn't: the create DTO
/// has no id field (and the API rejects undeclared properties), so the
/// server assigns its own cuid2 on insert and [reconcileFromServer]
/// handles the id-reassignment path via
/// [SyncQueueRepository.remapCollectionId].
///
/// ## Atomicity
///
/// Every mutation method wraps its local writes **and** the matching
/// sync-queue enqueues in a single [GeneratedDatabase.transaction]. If
/// an enqueue fails (e.g. queue table constraint), the local write
/// rolls back so the on-disk state cannot drift away from the sync
/// log. [reconcileFromServer] applies the same rule to the local
/// upsert + the optional `markCompleted` of the originating queue
/// entry: either both land or neither does.
///
/// ## Current-user boundary
///
/// `updateCollectionEntry`, `removeFromCollection`,
/// `removeUnconfirmedEntry`, `addCopy`, `removeCopy`, `writeOwnedCopy`,
/// `watchEntry` and `watchCopies` filter by
/// `userId == currentUserId` in addition to `id`. A caller
/// that guesses another user's row id cannot mutate or observe it.
/// The mutation methods preflight the row for the current user and
/// throw [StateError] if it does not exist, or, from `addCopy`,
/// [CollectionEntryNotFound]; the transaction then
/// rolls back without enqueuing a sync op. `removeUnconfirmedEntry` and
/// `writeOwnedCopy` write nothing instead.
///
/// `reconcileFromServer` and `mergeFromServer` extend the same boundary
/// to inbound server responses: they verify `serverEntry.userId ==
/// currentUserId` and throw [StateError] if the response is for a
/// different user. A wrong/stale server response or a buggy caller
/// cannot inject another user's collection row into this repository's
/// cache.
///
/// ## Disposal (#135 / #138 / #150)
///
/// The instance is fixed to one user at construction, so it lives in the
/// **user-session scope** and is disposed whenever that scope pops — which
/// is any exit from the active user session, not only an authentication
/// change: sign-out or session loss, a server switch
/// (`ServerContextImpl.background()`), suspend, and context dispose. Its
/// Drift streams, however, are tied to the per-server [ServerDatabase],
/// which outlives that scope — so disposal is the
/// shared [WatchDisposal] contract, exactly as for
/// `SyncQueueRepositoryImpl` and `HouseholdRepositoryImpl`. Without it, a
/// `watchCollection()` subscription taken under user A would keep
/// emitting A's frozen rows after A signs out and B signs in.
///
/// The contract splits by return type: after `onDispose()` the
/// `Future`-returning methods throw [StateError], while the `watch*`
/// methods **close** rather than error — a
/// live subscription ends with `onDone` on the scope pop, and a call made
/// after disposal returns an already-closed stream. The container calls
/// `onDispose` when the user scope pops, because the repository is
/// `Disposable`.
///
/// ## Copies (#1134)
///
/// An entry's copies are rows of their own, in `collection_copies`
/// ([CollectionCopiesDao]). [addToCollection] and [addCopy] insert one for each
/// copy they queue, local-only, under the id its op holds. [removeCopy] marks
/// its copy `removed_at` and leaves it, so a removal that is discarded can
/// bring it back. [removeUnconfirmedEntry] does that for every copy of an
/// entry. [removeFromCollection] marks none: the tombstone hides the
/// entry's copies, and keeps them as they are for the same discard. So a
/// mark always belongs to a queued removal of that one copy, and a marked
/// copy is always out of the quantity.
///
/// `quantity` moves by one for each copy added or removed, whether or not the
/// rest of the entry's copies are cached. Counting the cached ones instead
/// would be wrong for an entry cached before copies were: a quantity of 2 with
/// none cached becomes 3 with one, and a count would then say 1, and remove
/// the entry with that copy. Where every copy is cached the two agree. An
/// entry whose quantity reaches 0 is tombstoned.
///
/// A write from the server is different: a snapshot holds every copy the
/// entry owns. [mergeFromServer] and [reconcileFromServer] put its copies in
/// place of the stored ones, and the quantity is the server's count of them.
/// The ops still queued behind an acknowledgement are then replayed over the
/// snapshot ([replayCollectionOps]), which leaves the server's copies, the
/// ones the queued adds make and the marks of the queued removals, and
/// counts what the entry owns among them. So a copy is stored only while the
/// server owns it or an op still queued makes it, and marked only while a
/// removal still queued takes it.
///
/// A discard starts from the copy of the server's entry the row recorded
/// ([CollectionServerCopy], #548): [discardQueuedOp] replays the ops left
/// queued over it the same way. A row that recorded none has no snapshot to
/// start from. There the discard moves the quantity by one again for each
/// copy it deletes or brings back, and only where the op it discards still
/// shows in the stored copies. A live entry never counts none: one such a
/// discard brings back after a re-add had replaced its copies counts one,
/// and lists none until its ops settle, or until the next full read once
/// nothing is queued for it.
///
/// An entry can't own more than `GameCollectionRepository.maxCopies`. An add of
/// more throws [CollectionCopyLimitExceeded] before the transaction. One that
/// passes it together with what a live row owns throws it inside the
/// transaction, before anything is written: only there is the row read as it
/// is.
///
/// ## Validation
///
/// `addToCollection.quantity` must be `> 0`, and `updateCollectionEntry` must
/// set or clear at least one field and must not do both to one. Each throws
/// [ArgumentError] **before** opening the transaction, so the local cache and
/// sync queue stay untouched on invalid input. Removing an entry uses
/// [removeFromCollection], not `addToCollection(quantity: 0)`.
///
/// ## Tombstones
///
/// `deletedAt` is the canonical tombstone marker (matches the model's
/// [GameCollection.isDeleted] / [GameCollection.deletedAt]). The
/// partial unique index on `(user_id, platform_game_id, medium)
/// WHERE deleted_at IS NULL` lets tombstoned rows coexist with a
/// fresh row for the same triplet, which is what makes the
/// resurrect path in [addToCollection] safe.
///
/// Read and mutation paths all exclude tombstones explicitly:
///
/// - [getCollection] / [watchCollection] filter `deletedAt IS NULL`.
/// - [getCollectionEntry] filters `deletedAt IS NULL`.
/// - [watchEntry] filters `deletedAt IS NULL` so subscribers see
///   `null` (not the tombstoned row) after [removeFromCollection].
/// - [updateCollectionEntry] preflight filters `deletedAt IS NULL`,
///   so an id whose row is tombstoned throws [StateError] rather
///   than silently mutating a removed entry.
/// - [addCopy]'s preflight does the same.
/// - [removeFromCollection] is idempotent: re-removing an already
///   tombstoned row is a silent no-op returning `null`, neither bumping
///   `deletedAt` nor enqueuing a second `RemoveFromCollectionOperation`.
///   So is [removeCopy], for a copy already marked or an entry already
///   tombstoned.
///
/// Tombstones are physically purged when the server confirms a
/// removal: by [reconcileFromServer] when it returns a tombstone, or
/// by [confirmRemoved] when it reports the removal already done. The
/// purge is SURGICAL, and the same for both: it deletes tombstones
/// and server-confirmed live rows for the matching triplet, but
/// preserves any local-only live row
/// (`deletedAt == null && isLocalOnly == true`) that represents
/// an unsynced re-add intent. See [reconcileFromServer] for the
/// race scenario the carve-out defends against.
///
/// A local-only row is usually one an entry add still queued creates. It can
/// also be an entry the server has removed that an add still queued will
/// acquire again (#1134, [_settleRemoved]): a copy add, so it may have no
/// entry add queued. That row is live while the ops queued for it leave it a
/// copy, and removed otherwise, and it is never purged while such an add is
/// queued: the add's answer is stored over it, and the game it names stays
/// cached for that. Every local-only row has an add queued for it: when a
/// discard leaves one with none, the row is deleted ([discardQueuedOp]).
///
/// A purge can end the user's `collection` records (#469). Their record
/// for a platform game ends once they have no entry on it, in any medium,
/// live, tombstoned or local-only. Their record for the game ends once
/// they have no entry on any of its platform games. Cached `games` and
/// `platform_games` rows that no one can read then are deleted.
///
/// Each transaction that purges, a merge of a server tombstone included,
/// releases the platform games it purged in one call, after its last
/// write to `game_collections`. So a spared re-add, or a live entry the
/// same merge writes after a tombstone, still holds the record. A discard
/// that deletes its row releases the same way. A hydrate page in flight can
/// lose its rows to a release: see `GameCollectionHydrator`.
///
/// A confirmed removal is also counted, so a hydrate page the server
/// answered before it cannot write the entry back: see [removalMark].
///
/// ## Resurrection preserves play history
///
/// When [addToCollection] finds a tombstoned row for the same
/// `(userId, platformGameId, medium)` triplet, it resurrects that
/// row rather than inserting a new one. The resurrection
/// deliberately preserves per-game metadata that is NOT tied to
/// the current ownership state:
///
/// - **Play history** (`playCount`, `lastPlayed`): factual records
///   of past plays. The user removing an entry means "I don't own
///   this anymore", not "I never played this." Orphaning play
///   stats on every removal would lose data BGG-style tracking
///   relies on (games-I've-played extends past current
///   ownership). The resurrection update does not touch these
///   columns.
/// - **Opinion fields** (`playAgain`, `favorite`): the user's
///   opinion of the GAME, not of the current ownership entry.
///   Preserved on the same principle — surviving an
///   ownership-state toggle.
/// - **Rating / comment**: same semantic as the live-row update
///   path — if the caller supplies a new value, the prior value
///   is overwritten; if null/omitted, the prior value is
///   preserved (`Value.absent()` on the companion).
/// - **Copies and quantity**: the caller's copies replace any the
///   tombstone holds; those were tied to the previous ownership,
///   which is over. (Contrast the live-row branch, which ADDS to
///   them — a resurrected row is a fresh ownership declaration, not
///   an addition to the prior one.)
/// - **Lifecycle markers** (`deletedAt`, `isDirty`, `isLocalOnly`,
///   `updatedAt`): reset to "new local-only entry" state so the
///   row goes through the normal sync flow.
///
/// ## addToCollection / reconcileFromServer canonical-row lookup
///
/// Both methods need to find "the" canonical local row for a
/// `(userId, platformGameId, medium)` triplet — except the schema
/// permits multiple tombstoned rows per triplet, so a bare
/// [SingleOrNullSelectable.getSingleOrNull] throws [StateError] the
/// moment two or more tombstones coexist. Both methods therefore
/// use the same ordered+limited lookup helper, [_findCanonicalRow]:
///
/// ```text
/// ORDER BY (deletedAt IS NULL) DESC, JULIANDAY(updatedAt) DESC,
///   rowId DESC LIMIT 1
/// ```
///
/// which picks the live row if any, else the most recent tombstone,
/// else nothing — deterministically, never throws. `updatedAt` is
/// compared as an instant, not as its ISO-8601 text, which misorders
/// two values within one millisecond (#441). The `rowId DESC` tail
/// breaks ties when multiple rows fall in the same millisecond.
///
/// `addToCollection` branches on the result:
///
/// - **No row exists**: fresh insert with a new cuid2 id.
/// - **Live row exists**: add the copies to it (rating/comment
///   overwritten only if the caller supplied them; existing values
///   otherwise preserved).
/// - **Tombstoned row(s) exist, no live row**: resurrect the **most
///   recent** tombstone — see "Resurrection preserves play history"
///   above for the field-by-field semantics. Older tombstones are
///   left alone.
///
/// The first and last queue an `AddToCollectionOperation`, which makes
/// one copy, and an `AddCopyOperation` for each further one. A live row
/// queues an `UpdateCollectionOperation` for a rating or comment, and an
/// `AddCopyOperation` for every copy: the server makes no copy for an
/// entry add of a game the user owns.
///
/// `reconcileFromServer` uses the same helper to detect id
/// reassignment and tombstone confirmation — see [reconcileFromServer]
/// for the full flow.
class GameCollectionRepositoryImpl
    with WatchDisposal
    implements GameCollectionRepository {
  GameCollectionRepositoryImpl({
    required this._db,
    required this._syncQueue,
    required String currentUserId,
    required this._clock,
  }) : _userId = currentUserId,
       _access = GameCacheAccess(_db),
       _copies = CollectionCopiesDao(_db),
       _excluded = ExcludedGamesDao(
         _db,
         userId: currentUserId,
         syncQueue: _syncQueue,
       );

  final ServerDatabase _db;
  final SyncQueueRepository _syncQueue;
  final String _userId;

  /// Ends the user's `collection` records once their last entry for a
  /// platform game goes (#469).
  final GameCacheAccess _access;

  /// The rows of the entries' copies (#1134).
  final CollectionCopiesDao _copies;

  /// The user's excluded games, which name the entries (#493): they move
  /// with an entry's id, and go with a discarded add of it.
  final ExcludedGamesDao _excluded;

  /// The platform games the open transaction purged entries on, and a
  /// merge's whole page, for it to release once its other writes are done
  /// (#469). Open only inside [_purgingTransaction], which
  /// [reconcileFromServer], [confirmRemoved], [mergeFromServer] and
  /// [discardQueuedOp] run in, and null again once they release or throw, so
  /// a purge anywhere else throws rather than skipping its release.
  ///
  /// A field, not a parameter through [_writeServerEntry]: drift runs the
  /// transactions on one database one at a time, so two never share it.
  Set<String>? _released;

  /// Local id → server id, for every entry move this repository has
  /// recorded or read from `collection_moves`
  /// ([reconciledCollectionEntryId], #693). Never shrinks: a move is never
  /// undone.
  final Map<String, String> _moves = {};

  /// The moves the open transaction has written, for [_purgingTransaction]
  /// to add to [_moves] once it commits (#693). Open and closed with
  /// [_released], and a field for the same reason: so the callers of
  /// [_writeServerEntry] need not carry it.
  Map<String, String>? _moving;

  /// Local copy id → server copy id, for every copy an acknowledgement
  /// through this repository has moved ([reconciledCopyId], #1134). In
  /// memory only: nothing stores a copy's move.
  final Map<String, String> _copyMoves = {};

  /// The copy moves the open transaction has made, for [_purgingTransaction]
  /// to add to [_copyMoves] once it commits. Open and closed with [_moving].
  Map<String, String>? _movingCopies;

  /// Server-corrected time source (#12). Every consensus-relevant
  /// timestamp this repository produces — tombstone `deletedAt`,
  /// `updatedAt` (including resurrection), fresh-insert `createdAt` —
  /// comes from [ClockService.nowUtc], never `DateTime.now()`, so a
  /// device with a skewed wall clock cannot win (or lose) cross-device
  /// tombstone tiebreaks by virtue of the skew. UI-display timestamps
  /// carried on the model (`lastPlayed`, `lastUpdated`) are caller- or
  /// server-supplied and are not produced here.
  final ClockService _clock;

  /// What [removalMark] reads. It moves on each removal
  /// [reconcileFromServer] and [confirmRemoved] confirm through this
  /// instance, and on each discard through it that deletes an entry the
  /// server had yet to see ([_deleteUnseen]) or settles a row with no copy of
  /// the server's to go back to ([_discard], #548). It moves too on
  /// [removalMark]'s read of a row such a discard through another instance
  /// settled, or of an entry whose add got stuck after a read was left to it
  /// ([_leftToAdd]).
  int _mark = 0;

  /// The rows stamped [_olderThanAnyServerCopy] that the last [removalMark]
  /// read found, less any whose server copy a merge has seen since. A row
  /// [removalMark] finds outside it moves the mark.
  Set<String> _counted = {};

  /// Where [_mark] stood after each triplet's latest confirmed removal,
  /// keyed by `(platformGameId, wire medium)`.
  final Map<(String, String), int> _removedAt = {};

  /// Entries a read found owned on the server while a removed row kept for an
  /// add still to be sent stood in their place ([_reacquire]), so nothing was
  /// stored (#1134). If that add gets stuck, no answer brings the entry, and
  /// a read of what changed since may not: [removalMark] moves the mark then,
  /// for the next read to be of everything. In memory, as the mark is: the
  /// first read of a session is of everything anyway.
  final Set<String> _leftToAdd = {};

  @override
  String get disposedRepositoryName => 'GameCollectionRepository';

  // ── Reads ──────────────────────────────────────────────────────────────────

  @override
  Future<List<GameCollection>> getCollection() async {
    checkNotDisposed();
    final rows = await (_db.select(
      _db.gameCollectionsTable,
    )..where((t) => t.userId.equals(_userId) & t.deletedAt.isNull())).get();
    return rows.map(_mapRow).toList();
  }

  @override
  Future<GameCollection?> getCollectionEntry({
    required String platformGameId,
    required GameMedium medium,
  }) async {
    checkNotDisposed();
    final row =
        await (_db.select(_db.gameCollectionsTable)..where(
              (t) =>
                  t.userId.equals(_userId) &
                  t.platformGameId.equals(platformGameId) &
                  t.medium.equals(medium.toWire()) &
                  t.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    return row == null ? null : _mapRow(row);
  }

  @override
  Future<Set<String>> getLocalOnlyIds() async {
    checkNotDisposed();
    final rows =
        await (_db.select(_db.gameCollectionsTable)..where(
              (t) => t.userId.equals(_userId) & t.isLocalOnly.equals(true),
            ))
            .get();
    return {for (final row in rows) row.id};
  }

  // ── Mutations ──────────────────────────────────────────────────────────────

  @override
  Future<({GameCollection entry, List<QueuedCollectionOp> queued})>
  addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int quantity = 1,
    int? rating,
    String? comment,
  }) async {
    checkNotDisposed();
    // Validate BEFORE opening the transaction so the cache and the
    // sync queue stay untouched on bad input. A zero or negative
    // quantity makes no business sense: there is no copy to add. Use
    // [removeFromCollection] to delete an entry.
    if (quantity <= 0) {
      throw ArgumentError.value(
        quantity,
        'quantity',
        'must be positive (use removeFromCollection to delete an entry)',
      );
    }
    if (quantity > GameCollectionRepository.maxCopies) {
      throw CollectionCopyLimitExceeded(requested: quantity);
    }

    return _db.transaction(() async {
      final now = _clock.nowUtc();
      final wireMedium = medium.toWire();

      final existing = await _findCanonicalRow(
        platformGameId: platformGameId,
        wireMedium: wireMedium,
      );

      final queued = <QueuedCollectionOp>[];
      final String entryId;
      // The copies left to add one by one: all of them to a live entry, and
      // all but the one the entry add makes otherwise.
      var copiesToAdd = quantity;

      if (existing != null && existing.deletedAt == null) {
        // Live row: add the copies to it. Preserve existing rating/comment
        // unless the caller supplied a new value.
        //
        // The total is checked against this row, read in the transaction:
        // the caller's own check may have used an earlier read, or none.
        _checkRoomFor(quantity, held: existing.quantity);
        entryId = existing.id;
        await _edit(
          existing,
          GameCollectionsTableCompanion(
            quantity: Value(existing.quantity + quantity),
            rating: rating != null ? Value(rating) : const Value.absent(),
            comment: comment != null ? Value(comment) : const Value.absent(),
          ),
          at: now,
        );
        // An entry add for an owned game would change nothing on the server
        // but the rating and comment it carries, so those go as the edit
        // they are, ahead of the copies.
        if (rating != null || comment != null) {
          queued.add(
            await _enqueue(
              UpdateCollectionOperation(
                collectionId: entryId,
                rating: rating,
                comment: comment,
              ),
            ),
          );
        }
      } else {
        if (existing == null) {
          // Fresh insert. cuid2 id — matches the backend's id format
          // (the backend uses cuid2 explicitly). The server assigns its
          // own id (the create DTO has no id field), so a different
          // canonical id comes back and `reconcileFromServer` calls
          // `_syncQueue.remapCollectionId` to rewrite any pending
          // ops still referencing this local id.
          entryId = cuid();
          await _db
              .into(_db.gameCollectionsTable)
              .insert(
                GameCollectionsTableCompanion.insert(
                  id: entryId,
                  userId: _userId,
                  platformGameId: platformGameId,
                  medium: wireMedium,
                  quantity: Value(quantity),
                  rating: Value(rating),
                  comment: Value(comment),
                  isDirty: const Value(true),
                  isLocalOnly: const Value(true),
                  createdAt: now,
                  updatedAt: now,
                ),
              );
        } else {
          // Resurrect the most recent tombstone. Keep the id (server
          // may still know about it from a prior sync) and the
          // per-game metadata that survives ownership toggles — see
          // the "Resurrection preserves play history" section in the
          // class doc for the full rationale.
          //
          // What this write TOUCHES (lifecycle + caller-supplied):
          //   - deletedAt:    cleared (alive again)
          //   - isDirty:      true (queued for sync)
          //   - isLocalOnly:  true (server hasn't seen this
          //                   re-add yet; reconcileFromServer
          //                   will flip it back after the AddOp
          //                   completes)
          //   - updatedAt:    now
          //   - quantity:     caller-supplied value (a fresh
          //                   ownership declaration, NOT an
          //                   addition to the prior copies), and
          //                   the copies with it
          //   - rating:       caller-supplied IF provided;
          //                   else preserved
          //   - comment:      caller-supplied IF provided;
          //                   else preserved
          //
          // What this write LEAVES UNTOUCHED (preserved per-game
          // metadata):
          //   - playCount:    factual play history
          //   - lastPlayed:   factual play history
          //   - playAgain:    opinion about the game itself
          //   - favorite:     opinion about the game itself
          //   - lastUpdated:  display-only timestamp
          //
          // The Value.absent() guards on rating/comment match the
          // live-row branch's "null means leave-unchanged" semantic,
          // closing an asymmetry where the resurrection
          // branch always overwrote with whatever the caller passed
          // (including null) while the live-row branch preserved.
          //
          // A local edit like any other, which sets isDirty and updatedAt:
          // the tombstone of a removal still queued keeps the server's copy
          // that removal recorded (#548).
          entryId = existing.id;
          await _edit(
            existing,
            GameCollectionsTableCompanion(
              quantity: Value(quantity),
              rating: rating != null ? Value(rating) : const Value.absent(),
              comment: comment != null ? Value(comment) : const Value.absent(),
              deletedAt: const Value(null),
              isLocalOnly: const Value(true),
            ),
            at: now,
          );
          await _copies.replaceAll(entryId, const []);
        }

        final copyId = cuid();
        await _copies.insertLocal(
          entryId,
          CopyDraft.empty.toLocalCopy(id: copyId, createdAt: now),
        );
        copiesToAdd--;
        queued.add(
          await _enqueue(
            AddToCollectionOperation(
              localId: entryId,
              platformGameId: platformGameId,
              medium: wireMedium,
              copyId: copyId,
              rating: rating,
              comment: comment,
            ),
          ),
        );
      }

      for (var i = 0; i < copiesToAdd; i++) {
        queued.add(await _addLocalCopy(entryId, at: now));
      }

      final row = await (_db.select(
        _db.gameCollectionsTable,
      )..where((t) => t.id.equals(entryId))).getSingle();
      return (entry: _mapRow(row), queued: queued);
    });
  }

  @override
  Future<QueuedCollectionOp> addCopy({
    required String collectionId,
    CopyDraft draft = CopyDraft.empty,
  }) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final now = _clock.nowUtc();

      // An id whose entry moved takes the copy where it went (#693).
      final (id: target, row: existing) = await _followingMoves(
        collectionId,
        _liveRow,
      );
      if (existing == null) throw CollectionEntryNotFound(collectionId);
      _checkRoomFor(1, held: existing.quantity);

      await _edit(
        existing,
        GameCollectionsTableCompanion(quantity: Value(existing.quantity + 1)),
        at: now,
      );
      return _addLocalCopy(target, draft: draft, at: now);
    });
  }

  @override
  Future<QueuedCollectionOp?> removeCopy({
    required String collectionId,
    required String copyId,
    PartialDate? removedOn,
    GameRemovalReason? reason,
  }) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final now = _clock.nowUtc();

      // An id whose entry moved loses the copy where it went (#693).
      final (id: target, row: existing) = await _followingMoves(
        collectionId,
        _anyRow,
      );
      if (existing == null) throw _noEntry(collectionId);
      // Already on its way out with its entry, whether or not it is cached.
      if (existing.deletedAt != null) return null;
      final copy = await _copies.find(entryId: target, copyId: copyId);
      if (copy == null) {
        throw StateError(
          'Copy $copyId of GameCollection entry $target not found',
        );
      }
      // Already on its way out by its own removal.
      if (copy.removedAt != null) return null;

      // The entry goes with the last copy it owns, as removeFromCollection
      // takes it. The op does not say so: a replay and a discard read it off
      // the entry as it then stands.
      final isLast = existing.quantity <= 1;
      await _edit(
        existing,
        GameCollectionsTableCompanion(
          quantity: Value(isLast ? 0 : existing.quantity - 1),
          deletedAt: isLast ? Value(now) : const Value.absent(),
        ),
        at: now,
      );
      return _removeStoredCopy(
        target,
        copyId,
        at: now,
        removedOn: removedOn,
        reason: reason,
      );
    });
  }

  @override
  Future<void> writeOwnedCopy(String collectionId, CollectionCopy copy) async {
    checkNotDisposed();
    return _db.transaction(() async {
      // A removed entry keeps its copies for a discard of the removal, so
      // theirs are written too.
      final (id: target, row: entry) = await _followingMoves(
        collectionId,
        _anyRow,
      );
      if (entry == null) return;
      final cached = await _copies.writeValues(target, copy);

      // A read made before the edit brings the copy without it, stamped as
      // the copy this device holds of the entry, and is stored over that
      // when it is stamped no earlier. So what holds the server's stamp
      // moves on to the earliest the server can have stamped the edit
      // ([_stampedForAnEdit]): a read made before the edit is then older,
      // and one made after it is not (#548).
      if (!entry.isDirty && !entry.isLocalOnly) {
        // A row a discard left with values the server never had loses to
        // any read, the one made before the edit included. The caller reads
        // the entry again.
        if (!cached ||
            entry.updatedAt.isAtSameMomentAs(_olderThanAnyServerCopy)) {
          return;
        }
        await (_db.update(
          _db.gameCollectionsTable,
        )..where((t) => t.id.equals(target))).write(
          GameCollectionsTableCompanion(
            updatedAt: Value(_stampedForAnEdit(entry.updatedAt)),
          ),
        );
        return;
      }

      // The server has the edit, so a discard of a change still queued for
      // the entry must not take it back. A copy the recorded copy doesn't
      // list is left to the read that follows.
      final recorded = CollectionServerCopy.decode(entry.serverCopy);
      final edited = recorded == null ? null : _withValuesOf(recorded, copy);
      if (edited == null) return;
      await (_db.update(
        _db.gameCollectionsTable,
      )..where((t) => t.id.equals(target))).write(
        GameCollectionsTableCompanion(serverCopy: Value(edited.encode())),
      );
    });
  }

  /// The earliest stamp the server can give a write of an entry it last
  /// stamped [stamp]: a millisecond later. The server stamps an entry at each
  /// write, in whole milliseconds, by a clock that moves on between two
  /// writes. An online copy edit is answered with the copy alone, so this is
  /// as near as this device comes to the entry's stamp for it.
  static DateTime _stampedForAnEdit(DateTime stamp) =>
      stamp.add(const Duration(milliseconds: 1));

  /// [recorded] with the values of [copy] in the copy it lists under that id,
  /// the ones [CollectionCopiesDao.writeValues] stores: its edition,
  /// condition, acquisition, value and note. Its key, and where it stands, are
  /// left as recorded. The entry is stamped as the server stamped the edit at
  /// the earliest ([_stampedForAnEdit]), so a read made before the edit
  /// doesn't take its place ([_recordServerCopy]). Null when [recorded] lists
  /// no copy under that id.
  ///
  /// Keep the values in step with that method's: one it stores and this
  /// leaves out is an online edit a later discard takes back.
  static CollectionServerCopy? _withValuesOf(
    CollectionServerCopy recorded,
    CollectionCopy copy,
  ) {
    final copies = recorded.snapshot.copies;
    if (!copies.any((listed) => listed.id == copy.id)) return null;
    final entry = recorded.snapshot.entry;
    return CollectionServerCopy(
      snapshot: recorded.snapshot.copyWith(
        entry: entry.copyWith(updatedAt: _stampedForAnEdit(entry.updatedAt)),
        copies: [
          for (final listed in copies)
            if (listed.id == copy.id)
              listed.copyWith(
                release: copy.release,
                condition: copy.condition,
                acquiredOn: copy.acquiredOn,
                acquiredFrom: copy.acquiredFrom,
                pricePaid: copy.pricePaid,
                currentValue: copy.currentValue,
                note: copy.note,
              )
            else
              listed,
        ],
      ),
      superseded: recorded.superseded,
    );
  }

  @override
  Future<
    ({
      GameCollection entry,
      String syncQueueId,
      UpdateCollectionOperation operation,
    })
  >
  updateCollectionEntry({
    required String id,
    int? rating,
    bool? playAgain,
    bool? favorite,
    String? comment,
    Set<ClearableEntryField> clear = const {},
  }) async {
    checkNotDisposed();
    final clearsRating = clear.contains(ClearableEntryField.rating);
    final clearsComment = clear.contains(ClearableEntryField.comment);
    UpdateCollectionOperation updateOf(String collectionId) =>
        UpdateCollectionOperation(
          collectionId: collectionId,
          rating: rating,
          playAgain: playAgain,
          favorite: favorite,
          comment: comment,
          clear: clear,
        );
    // Nothing set and nothing cleared is an update with nothing in it: the
    // transport rejects that as an empty patch, so queueing it would leave
    // an operation that can never be delivered.
    if (updateOf(id).isEmpty) {
      throw ArgumentError.value(
        null,
        'fields',
        'at least one field must be supplied or cleared — an update with '
            'nothing in it cannot be sent',
      );
    }
    // The transport refuses this too, and it doesn't say which was meant.
    if ((rating != null && clearsRating) ||
        (comment != null && clearsComment)) {
      throw ArgumentError.value(
        clear.map((field) => field.name).toList(),
        'clear',
        'names a field that is also being set',
      );
    }

    return _db.transaction(() async {
      final now = _clock.nowUtc();

      // An id whose entry moved is edited where it went (#693).
      final (id: target, row: existing) = await _followingMoves(id, _liveRow);
      if (existing == null) throw _noLiveEntry(id);

      await _edit(
        existing,
        GameCollectionsTableCompanion(
          // A field being cleared is null here, and is written as that.
          rating: rating != null || clearsRating
              ? Value(rating)
              : const Value.absent(),
          playAgain: playAgain != null
              ? Value(playAgain)
              : const Value.absent(),
          favorite: favorite != null ? Value(favorite) : const Value.absent(),
          comment: comment != null || clearsComment
              ? Value(comment)
              : const Value.absent(),
        ),
        at: now,
      );

      final queued = await _enqueue(updateOf(target));

      final row =
          await (_db.select(
                _db.gameCollectionsTable,
              )..where((t) => t.id.equals(target) & t.userId.equals(_userId)))
              .getSingle();
      return (
        entry: _mapRow(row),
        syncQueueId: queued.syncQueueId,
        operation: queued.operation,
      );
    });
  }

  @override
  Future<({String syncQueueId, RemoveFromCollectionOperation operation})?>
  removeFromCollection(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final now = _clock.nowUtc();

      // An id whose entry moved is removed where it went (#693).
      final (id: target, row: existing) = await _followingMoves(id, _anyRow);
      // Genuinely missing or cross-user: throw to keep the existing
      // contract for callers that pass an id they shouldn't.
      if (existing == null) throw _noEntry(id);
      if (existing.deletedAt != null) {
        // Already tombstoned. Re-remove is an idempotent silent
        // no-op: no DB write, no second
        // [RemoveFromCollectionOperation] enqueued. The server
        // already received the original removal. Nothing was queued, so
        // there is nothing to report.
        return null;
      }

      // Tombstone via deletedAt. The partial unique index ignores
      // tombstoned rows, so a subsequent addToCollection on the same
      // triplet can resurrect this row (see addToCollection).
      // Physical purge happens later, via reconcileFromServer or
      // confirmRemoved. The quantity and the copies stay as they are, for a
      // discard of the removal to bring back: a removed entry hides its
      // copies, and a copy is marked only by a removal of its own.
      await _edit(
        existing,
        GameCollectionsTableCompanion(deletedAt: Value(now)),
        at: now,
      );

      return _enqueue(
        RemoveFromCollectionOperation(
          collectionId: target,
          reason: reason,
          removedOn: removedOn ?? today(),
          removedOnAssumed: removedOn == null,
        ),
      );
    });
  }

  @override
  Future<List<QueuedCollectionOp>?> removeUnconfirmedEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) async {
    checkNotDisposed();
    return _db.transaction(() async {
      final now = _clock.nowUtc();

      final (id: target, row: existing) = await _followingMoves(id, _anyRow);
      if (existing == null ||
          existing.deletedAt != null ||
          !existing.isLocalOnly) {
        return null;
      }
      final owned = [
        for (final copy in await _copies.ofEntry(target))
          if (copy.removedAt == null) copy.id,
      ];
      // A live entry always counts one or more. Should one count none, it is
      // the entry's own removal that takes it: an empty list would read as
      // removed already, and nothing would be sent.
      if (owned.isEmpty || owned.length < existing.quantity) return null;

      await _edit(
        existing,
        GameCollectionsTableCompanion(
          quantity: const Value(0),
          deletedAt: Value(now),
        ),
        at: now,
      );
      return [
        for (final copyId in owned)
          await _removeStoredCopy(
            target,
            copyId,
            at: now,
            removedOn: removedOn,
            reason: reason,
          ),
      ];
    });
  }

  @override
  PartialDate today() {
    final local = _clock.nowUtc().toLocal();
    return PartialDate.day(local.year, local.month, local.day);
  }

  @override
  PartialDate latestToday() {
    // UTC+14 reaches each day first.
    final there = _clock.nowUtc().add(const Duration(hours: 14));
    return PartialDate.day(there.year, there.month, there.day);
  }

  /// Queues [operation] and returns it with its queue entry's id.
  Future<({String syncQueueId, T operation})> _enqueue<T extends SyncOperation>(
    T operation,
  ) async {
    final queued = await _syncQueue.enqueue(operation);
    return (syncQueueId: queued.id, operation: operation);
  }

  /// Puts a copy the server has yet to see under [entryId], and queues the op
  /// that adds it, under the same id. Runs inside the caller's transaction,
  /// which moves the entry's quantity.
  Future<QueuedCollectionOp> _addLocalCopy(
    String entryId, {
    required DateTime at,
    CopyDraft draft = CopyDraft.empty,
  }) async {
    // The copy's id and the add's idempotency key, so it is minted once.
    final copyId = cuid();
    await _copies.insertLocal(
      entryId,
      draft.toLocalCopy(id: copyId, createdAt: at),
    );
    return _enqueue(
      AddCopyOperation(
        collectionId: entryId,
        clientRequestId: copyId,
        draft: draft,
      ),
    );
  }

  /// Marks the copy [copyId], which the entry [entryId] owns, as being removed,
  /// and queues the op that removes it. Runs inside the caller's transaction,
  /// which moves the entry's quantity. A null [removedOn] records [today], and
  /// the op says that date was assumed.
  Future<QueuedCollectionOp> _removeStoredCopy(
    String entryId,
    String copyId, {
    required DateTime at,
    required PartialDate? removedOn,
    required GameRemovalReason? reason,
  }) async {
    await _copies.markRemoved(copyId, at: at);
    return _enqueue(
      RemoveCopyOperation(
        collectionId: entryId,
        copyId: copyId,
        reason: reason,
        removedOn: removedOn ?? today(),
        removedOnAssumed: removedOn == null,
      ),
    );
  }

  /// Throws [CollectionCopyLimitExceeded] when [requested] more copies would
  /// take an entry that owns [held] past the limit.
  static void _checkRoomFor(int requested, {required int held}) {
    if (held > GameCollectionRepository.maxCopies - requested) {
      throw CollectionCopyLimitExceeded(requested: requested, held: held);
    }
  }

  /// Writes [changes] to the entry [row], read in the caller's transaction, as
  /// a local edit made at [at]: the row is dirty from then on.
  ///
  /// The first on a clean row records the server's copy of the entry, which
  /// the row is until then ([_serverCopyOf], #548), so it runs before the
  /// caller changes the entry's copies or queues the change. A row already
  /// dirty keeps the copy it recorded, or none.
  Future<void> _edit(
    GameCollectionsTableData row,
    GameCollectionsTableCompanion changes, {
    required DateTime at,
  }) async {
    final serverCopy = row.isDirty
        ? const Value<String?>.absent()
        : Value(await _serverCopyOf(row));
    await (_db.update(
      _db.gameCollectionsTable,
    )..where((t) => t.id.equals(row.id) & t.userId.equals(_userId))).write(
      changes.copyWith(
        isDirty: const Value(true),
        updatedAt: Value(at),
        serverCopy: serverCopy,
      ),
    );
  }

  /// The clean [row] as the server's copy of its entry, with the copies stored
  /// for it, for a first local change to record (#548). It runs before the
  /// change's own op is queued.
  ///
  /// Any op still queued for the entry is superseded, since a clean row shows
  /// none. One can be: a removal confirmed with nothing acquiring purges the
  /// row and leaves a stuck op queued before it, and a later read of the entry
  /// writes the row clean.
  ///
  /// None for a row the server has yet to see, and none for one stamped
  /// [_olderThanAnyServerCopy]: a discard left it holding values the server
  /// never had.
  Future<String?> _serverCopyOf(GameCollectionsTableData row) async {
    if (row.isLocalOnly ||
        row.updatedAt.isAtSameMomentAs(_olderThanAnyServerCopy)) {
      return null;
    }
    return CollectionServerCopy(
      snapshot: CollectionEntrySnapshot(
        entry: _mapRow(row),
        copies: await _copies.ofEntry(row.id),
      ),
      superseded: {
        for (final queued in await _syncQueue.getOutstandingOpsFor(row.id))
          queued.id,
      },
    ).encode();
  }

  /// The current user's row under [id], tombstoned or live.
  Future<GameCollectionsTableData?> _anyRow(String id) =>
      (_db.select(_db.gameCollectionsTable)
            ..where((t) => t.id.equals(id) & t.userId.equals(_userId)))
          .getSingleOrNull();

  /// The current user's live row under [id]. A tombstoned one is treated as
  /// "not found": mutating a removed entry would leave the local state
  /// inconsistent with what the user can see in the UI.
  Future<GameCollectionsTableData?> _liveRow(String id) async {
    final row = await _anyRow(id);
    return row?.deletedAt == null ? row : null;
  }

  static StateError _noEntry(String id) =>
      StateError('GameCollection entry $id not found for current user');

  static StateError _noLiveEntry(String id) => StateError(
    'GameCollection entry $id not found for current user '
    '(either absent or already removed)',
  );

  /// Reconciles a confirmed server response: [snapshot] is the entry as the
  /// server has it after the acknowledged op, with the copies it owns.
  ///
  /// ## Current-user boundary
  ///
  /// Verifies the entry's `userId == _userId` and throws [StateError]
  /// otherwise. The repository is scoped to a single user and cannot
  /// silently persist another user's row — a wrong/stale server
  /// response or a buggy caller is a programming error, not a data
  /// condition to absorb.
  ///
  /// ## Id reassignment + pending-op remap
  ///
  /// If the server returns a canonical id different from the local
  /// row's id (always, today: the server assigns ids itself, and the
  /// create DTO has no id field), every op still queued against the local
  /// id would otherwise be sent to the server with an id the server
  /// doesn't know, and drop out of this entry's later acknowledgements.
  /// This method calls [SyncQueueRepository.remapCollectionId] to rewrite
  /// those payloads BEFORE dropping the stale local row. If the backend ever
  /// honours client ids, this branch becomes a no-op (local.id ==
  /// the server's always) without any client-side change.
  ///
  /// ## The copy an add made (#1134)
  ///
  /// [copyMove] comes after that remap, so the removals it looks for are
  /// found under the server's entry id, and before the replay, which then
  /// sees them as they stand: naming the server's copy, or completed. See
  /// [_moveCopy].
  ///
  /// ## Tombstone confirmation (surgical purge)
  ///
  /// When the entry's `deletedAt` is non-null, the server has
  /// confirmed a removal. This call deletes every tombstone and
  /// every server-confirmed live row for the matching triplet —
  /// but preserves local-only resurrections
  /// (`deletedAt == null && isLocalOnly == true`) so the
  /// remove→add→stale-confirmation race doesn't clobber the user's
  /// pending re-add. See the interface doc for the race scenario;
  /// the predicate's exclusion clause is the carve-out.
  ///
  /// The server's entry is not upserted in this branch. The removal is
  /// counted for [removalMark]. An add still queued for the entry stands,
  /// though, and keeps it: see [_settleRemoved].
  ///
  /// ## An answer for an entry purged since
  ///
  /// A live entry with no row here and no cached game to store it under is
  /// an answer that arrives after the entry was purged with the last record
  /// of its game (#469). Either a second answer, to an op sent twice, or the
  /// first, to an op that outlived the purge because it acquires nothing: an
  /// edit stuck before the removal and retried once another device had added
  /// the game again, or an add an earlier version queued to raise a
  /// quantity. Nothing is stored for it, and the op is completed: the insert
  /// would fail its foreign key, and the next read brings the entry with its
  /// game.
  ///
  /// ## Live-entry upsert, then replay
  ///
  /// When the entry's `deletedAt` is null, the local row is
  /// upserted with `isDirty: false, isLocalOnly: false`, and the snapshot's
  /// copies take the place of the ones stored for it. If the
  /// local row had a different id, that stale row is dropped
  /// (after the remap), and the move is recorded for
  /// [reconciledCollectionEntryId] (#693). When ops are still queued
  /// for the entry, the ones after the acknowledged op are replayed over
  /// that first, and the row is stored dirty (#429) — see [_storeLive] and
  /// [_queuedBehind].
  ///
  /// A server-driven pull uses [mergeFromServer] instead, which
  /// gives way to a dirty or local-only row (#259).
  ///
  /// ## Sync-queue closure
  ///
  /// If [completedSyncQueueId] is provided, the matching queue
  /// entry is marked completed in the same Drift transaction. If
  /// any step throws, all writes roll back together.
  ///
  /// This is the one method whose caller is a background drain (#121)
  /// rather than the UI, so its post-disposal behaviour is worth stating:
  /// if the user-session scope pops between the send and the reconcile,
  /// this throws and the queue entry stays claimed until its lease runs
  /// out. Relaxing the [checkNotDisposed] guard would not change that —
  /// [SyncQueueRepository] is disposed by the same scope pop, so
  /// `markCompleted` (and `remapCollectionId`) would throw inside the
  /// transaction and roll the whole thing back anyway. The op is then sent
  /// again. A re-sent add can't duplicate the server row, because adding is
  /// an upsert on `(userId, platformGameId, medium)`, and a re-sent add of
  /// either kind can't duplicate the copy, because it goes out under the same
  /// key. The drain keeps one entry's ops in queue order, so the re-send goes
  /// out before any op queued behind it; the cost accepted is an op delivered
  /// while the re-send's claim still held it, which the re-send then
  /// overwrites (#430).
  @override
  Future<void> reconcileFromServer(
    CollectionEntrySnapshot snapshot, {
    String? completedSyncQueueId,
    CopyMove? copyMove,
  }) async {
    checkNotDisposed();
    final serverEntry = snapshot.entry;
    // Boundary check: fail fast BEFORE opening the transaction so
    // the local cache and sync queue stay untouched on a
    // misrouted server response.
    _checkServerEntryUser(serverEntry, caller: 'reconcileFromServer');

    return _purgingTransaction(() async {
      final local = await _moveQueueToServerId(serverEntry);
      if (copyMove != null) await _moveCopy(serverEntry.id, copyMove);

      // Before the markCompleted below, so the lookup still sees the
      // acknowledged op and can tell which of the others came after it.
      final behind = await _queuedBehind(
        serverEntry.id,
        acknowledged: completedSyncQueueId,
      );
      if (serverEntry.deletedAt != null) {
        await _settleRemoved(serverEntry, behind);
      } else if (local != null || await _isCached(serverEntry.platformGameId)) {
        await _storeLive(snapshot, local: local, behind: behind);
      }
      // Otherwise the answer is a late one, for an entry purged since with
      // the last record of its game (#469): there is no game to store it
      // under. The next read brings the entry with its game.

      // Close the loop with the queued op that triggered this server
      // write, if the caller knows which one it was. Drift's
      // zone-scoped transactions mean the sync-queue update
      // participates in the same transaction as the writes above:
      // if either step throws, both roll back together.
      if (completedSyncQueueId != null) {
        await _syncQueue.markCompleted(completedSyncQueueId);
      }
      await _releasePurged();

      if (serverEntry.deletedAt != null) {
        _countRemoval(
          platformGameId: serverEntry.platformGameId,
          wireMedium: serverEntry.medium.toWire(),
        );
      }
    });
  }

  /// Purges the triplet of the row [collectionId] names, as a tombstone
  /// confirmation does, and completes [completedSyncQueueId] in the same
  /// transaction (#121).
  ///
  /// The drain's answer to an already-removed 404, which carries no entry to
  /// reconcile. The triplet comes from the local row instead; with no row
  /// under that id there is nothing to purge, and only the op is completed.
  /// A purge is counted for [removalMark], as a returned tombstone's is.
  /// Like [reconcileFromServer], a scope popping mid-call throws and rolls
  /// both writes back, and the op is sent again.
  ///
  /// An add still queued for the entry keeps it, as it does under a returned
  /// tombstone ([_settleRemoved]). From a copy op this answer means the entry
  /// is gone, not just removed, so a copy add will be refused in its turn.
  /// Purging the row now would leave the refused add no game to be listed
  /// under. Kept, the row waits until the add is discarded, which deletes it
  /// ([discardQueuedOp]).
  ///
  /// [copyMove] comes first, as in [reconcileFromServer]: the ops replayed
  /// then name the copy as the server does ([_moveCopy]).
  @override
  Future<void> confirmRemoved(
    String collectionId, {
    required String completedSyncQueueId,
    CopyMove? copyMove,
  }) async {
    checkNotDisposed();
    return _purgingTransaction(() async {
      if (copyMove != null) await _moveCopy(collectionId, copyMove);
      final local = await _anyRow(collectionId);
      if (local != null) {
        await _settleRemoved(
          // The server sent no copy of the entry it removed, so a row kept
          // here records one older than any it holds: the row's stamp is this
          // device's, and a later read of the entry must not lose to it.
          _mapRow(local).copyWith(
            deletedAt: local.deletedAt ?? _clock.nowUtc(),
            updatedAt: _olderThanAnyServerCopy,
          ),
          await _queuedBehind(collectionId, acknowledged: completedSyncQueueId),
        );
      }
      await _syncQueue.markCompleted(completedSyncQueueId);
      await _releasePurged();
      if (local != null) {
        _countRemoval(
          platformGameId: local.platformGameId,
          wireMedium: local.medium,
        );
      }
    });
  }

  /// The stamp of an entry stored as the server never sent it (#190, #548):
  /// older than any copy the server holds.
  ///
  /// A clean row's `updatedAt` is otherwise the server's, or the earliest the
  /// server can have stamped an online copy edit since ([writeOwnedCopy]),
  /// and a merge keeps a clean row stamped later than the copy it brings. A
  /// row a discard settles with no copy of the server's to go back to holds
  /// values the server never had, so it must lose that comparison. So must
  /// the removed entry [confirmRemoved] records for a row it keeps: the
  /// server sent none.
  static final DateTime _olderThanAnyServerCopy = DateTime.utc(1970);

  /// Runs in a purging transaction: a discard can delete the row, or move it
  /// to the server's id. See [_discard].
  @override
  Future<bool> discardQueuedOp(String syncQueueId) async {
    checkNotDisposed();
    var discarded = false;
    await _purgingTransaction(() async {
      discarded = await _discard(syncQueueId);
      await _releasePurged();
    });
    return discarded;
  }

  /// [discardQueuedOp], inside its transaction: undoes the stuck op
  /// [syncQueueId] from the copy of the server's entry its row recorded
  /// ([CollectionServerCopy], #548), with no read of the server.
  ///
  /// ## Which ops the row shows
  ///
  /// A row with queued changes is its recorded copy with the ops still
  /// queued replayed over it, less the ones the copy superseded: an
  /// acknowledgement moved past those, or the first change to a clean row
  /// found them queued. So an op is **shown** unless the copy supersedes it.
  /// With no copy recorded, the ops are placed against the op delivered last
  /// for the entry, as its acknowledgement placed them ([_movedPast]), except
  /// on a clean row: that is the server's copy itself, it shows none, and a
  /// discard leaves it as it is.
  ///
  /// ## What the row becomes
  ///
  /// The op is deleted with the ops that go with it ([_takesLaterOps]), and
  /// the ops left are replayed over the copy again ([replayCollectionOps]):
  ///
  /// - **None left**: the row is the copy. A live entry is stored clean, as
  ///   the server sent it, with its copies ([_storeLive]). Under another id
  ///   than the row's, the row moves to it ([_writeServerEntry]). A removed
  ///   one takes the row with it, and the record it held (#469).
  /// - **Some left, and a copy under the row's id**: the row is stored dirty
  ///   with what the replay leaves, copies and marks included
  ///   ([_storeReplayed]). The copy stays recorded as it is.
  /// - **Some left, and no copy under the row's id**, because the server has
  ///   yet to see the entry, or holds it under another id: the replay starts
  ///   from a removed entry holding nothing ([_unseen]), and an add among the
  ///   ops makes the entry.
  ///
  /// A row left local-only with no add still queued for it is deleted
  /// ([_deleteUnseen]), as one a discarded entry add created always has
  /// been.
  ///
  /// ## A row with no copy to go by
  ///
  /// A row that was dirty before rows recorded the server's copy has none,
  /// and one whose copy won't decode is treated the same. Nothing stored
  /// says what the entry was, so the op is undone on the row as it stands
  /// ([_undoAlone], [_undoWithLaterOps]), which leaves the values an update
  /// set (#190). So is a row whose replay starts from nothing and revives
  /// nothing. Once nothing is queued for such a row, it is left clean and
  /// stamped [_olderThanAnyServerCopy], and the mark moves: the next read is
  /// of everything, and writes the server's copy over it.
  ///
  /// ## The user's excluded games
  ///
  /// The entry's exclusions and restores (#493) wait in its queue but are not
  /// its ops: the row shows none of them. An entry add that creates the entry
  /// and goes with the ops after it takes the ones queued after it too, and
  /// each excluded game is left as the ones still queued leave it
  /// ([_reflectExclusions]). A row the discard deletes takes its excluded
  /// games and every exclusion still queued for it with it
  /// ([_dropExclusions]).
  Future<bool> _discard(String syncQueueId) async {
    final read = await readQueuedDiscard(
      _syncQueue,
      syncQueueId,
      owns: (op) => op.collectionEntryId != null && op.changesEntry,
      refusal:
          'names an op that changes no collection entry: a household, event, '
          'collection sharing or excluded game op. Their own repositories '
          'discard those',
    );
    if (read == null) return false;
    final (:entry, operation: op) = read;
    if (op == null) {
      // Nothing it did can be read back, so there is nothing to undo.
      return _syncQueue.discardStuck(entry.id);
    }
    final target = op.collectionEntryId!;

    final row = await _anyRow(target);
    final copy = CollectionServerCopy.decode(row?.serverCopy);
    // Only the ops that change the entry: its exclusions and restores wait
    // in the lane, but the row shows none of them (#493).
    final queued = [
      for (final queuedOp in await _syncQueue.getOutstandingOpsFor(target))
        if (queuedOp.operation.changesEntry) queuedOp,
    ];
    // A clean row is the server's copy itself, and shows none of the ops
    // still queued for it, as its first change would record
    // ([_serverCopyOf]).
    final clean = row != null && !row.isDirty && !row.isLocalOnly;
    final superseded =
        copy?.superseded ??
        (clean ? const <String>{} : await _movedPast(target));
    final shown = {
      if (!clean)
        for (final queuedOp in queued)
          if (!superseded.contains(queuedOp.id)) queuedOp.id,
    };
    final at = queued.indexWhere((q) => q.id == entry.id);
    final earlier = queued.take(at < 0 ? queued.length : at).toList();
    final later = at < 0 ? const <SyncQueueEntry>[] : queued.sublist(at + 1);

    // What goes with it: every op queued after it, where they all assumed
    // it, and otherwise only the removals of the copy an add made, which
    // have nothing left to remove.
    final takesLaterOps = _takesLaterOps(
      op,
      row: row,
      isShown: shown.contains(entry.id),
      later: later,
    );
    final madeCopy = op.madeCopyId;
    final doomed = [
      for (final queuedOp in later)
        if (takesLaterOps ||
            (madeCopy != null && _removes(queuedOp.operation, madeCopy)))
          queuedOp,
    ];
    // An entry add that takes the ops after it takes the exclusions queued
    // after it too (#493): they excluded the entry it made, and without it
    // the server would refuse each as gone.
    final unexcluded = takesLaterOps && _createsEntry(op)
        ? await _exclusionsAfter(target, entry.id)
        : const <SyncQueueEntry>[];
    // One of those may be on its way to the server: an op behind a stuck
    // one is sent unless it is held. Its acknowledgement would bring back
    // what this discards.
    _checkNoneSent([...doomed, ...unexcluded]);

    // Checked in the statement that deletes it: an op another tab retried
    // since may be on its way to the server, so nothing is undone for it.
    if (!await _syncQueue.discardStuck(entry.id)) return false;
    for (final queuedOp in [...doomed, ...unexcluded]) {
      await _syncQueue.discard(queuedOp.id);
    }
    if (row == null || clean) {
      await _reflectExclusions(target, unexcluded);
      return true;
    }

    final kept = [
      ...earlier,
      for (final queuedOp in later)
        if (!doomed.contains(queuedOp)) queuedOp,
    ];
    final now = _clock.nowUtc();
    final recorded = copy?.snapshot;

    if (kept.isEmpty && recorded != null) {
      if (recorded.entry.isDeleted) {
        await _deleteRow(row);
        await _settleExclusionsIfGone(row.id);
      } else if (recorded.entry.id == row.id) {
        await _storeLive(recorded, local: row, behind: _nothingQueued);
        await _reflectExclusions(target, unexcluded);
      } else {
        await _writeServerEntry(recorded);
        await _reflectExclusions(recorded.entry.id, unexcluded);
      }
      return true;
    }

    // An entry the server has yet to see is held by the adds queued for
    // it, and by nothing else: a removal or an edit would not make the
    // server own it. With no add left it goes, as one a discarded entry add
    // created always has. An op still queued for it is left to be sent,
    // and settles without it.
    final held = kept.any((queuedOp) => _acquires(queuedOp.operation));

    final CollectionEntrySnapshot? from;
    if (recorded != null && recorded.entry.id == row.id) {
      from = recorded;
    } else if (recorded != null || row.isLocalOnly) {
      from = _unseen(row, removedAt: now, queued: queued);
    } else {
      from = null;
    }
    if (kept.isNotEmpty && from != null) {
      final left = replayCollectionOps(from, [
        for (final queuedOp in kept)
          if (shown.contains(queuedOp.id)) queuedOp,
      ], now: now);
      // Ops that revive nothing leave nothing of an entry that started from
      // nothing: the row is undone as it stands instead.
      if (identical(from, recorded) || left.entry.isLocalOnly) {
        // The server holds no entry the copy says it removed, so a row it
        // had yet to see stays one.
        final isLocalOnly =
            left.entry.isLocalOnly || (from.entry.isDeleted && row.isLocalOnly);
        if (isLocalOnly && !held) {
          // Its excluded games, and the exclusions still queued for it, go
          // with it (#493): there is nothing left here to exclude.
          await _dropExclusions(target);
          await _deleteUnseen(row);
        } else {
          await _storeReplayed(
            row,
            left,
            isLocalOnly: isLocalOnly,
            // An undo of several ops is a local write of its own.
            at: takesLaterOps ? now : null,
          );
          await _reflectExclusions(target, unexcluded);
        }
        return true;
      }
    }

    final undone = takesLaterOps
        ? await _undoWithLaterOps(
            op,
            row,
            earlier: earlier,
            doomed: doomed,
            kept: kept,
            shown: shown,
            now: now,
          )
        : await _undoAlone(
            op,
            row,
            later: later,
            kept: kept,
            shown: shown,
            now: now,
          );
    if (undone.isLocalOnly && !held) {
      await _dropExclusions(target);
      await _deleteUnseen(row);
      return true;
    }
    await _reflectExclusions(target, unexcluded);

    final settled = kept.isEmpty;
    await (_db.update(
      _db.gameCollectionsTable,
    )..where((t) => t.id.equals(row.id))).write(
      GameCollectionsTableCompanion(
        quantity: Value(undone.quantity),
        deletedAt: Value(undone.deletedAt),
        isDirty: Value(!settled),
        isLocalOnly: Value(undone.isLocalOnly),
        // A row nothing is queued for any more is left for the next read
        // to write over.
        updatedAt: settled
            ? Value(_olderThanAnyServerCopy)
            : takesLaterOps
            ? Value(now)
            : const Value.absent(),
        // Clean, it records no copy of the server's, readable or not.
        serverCopy: settled ? const Value(null) : const Value.absent(),
      ),
    );
    // Only a read of everything is sure to bring the entry: the server's
    // copy may not have changed since the last one.
    if (settled) _mark++;
    return true;
  }

  /// The removed entry, holding no copy, that [row] starts from when no copy
  /// of the server's is recorded under its id (#548): the server has yet to
  /// see the entry, or holds it under another id. The ops queued for the row
  /// are replayed over it, and an add among them makes the entry.
  ///
  /// It keeps the row's identity, and each of its per-game values that no op
  /// in [queued] sets or clears: every op still queued for the entry, the
  /// discarded one and the ones going with it included. The row had those
  /// values before any of the ops. Play history is one, which no op sets and
  /// a resurrected row keeps from its tombstone. A value one of them does set
  /// starts empty, so a discarded op takes its value with it: what the row
  /// held before that op is not stored.
  static CollectionEntrySnapshot _unseen(
    GameCollectionsTableData row, {
    required DateTime removedAt,
    required List<SyncQueueEntry> queued,
  }) {
    var rating = row.rating;
    var comment = row.comment;
    var favorite = row.favorite;
    var playAgain = row.playAgain;
    for (final queuedOp in queued) {
      switch (queuedOp.operation) {
        case AddToCollectionOperation(rating: final r, comment: final c):
          if (r != null) rating = null;
          if (c != null) comment = null;
        case UpdateCollectionOperation(
          rating: final r,
          comment: final c,
          favorite: final f,
          playAgain: final p,
          :final clear,
        ):
          if (r != null || clear.contains(ClearableEntryField.rating)) {
            rating = null;
          }
          if (c != null || clear.contains(ClearableEntryField.comment)) {
            comment = null;
          }
          if (f != null) favorite = null;
          if (p != null) playAgain = null;
        default:
          break;
      }
    }
    return CollectionEntrySnapshot(
      entry: GameCollection(
        id: row.id,
        userId: row.userId,
        platformGameId: row.platformGameId,
        medium: GameMedium.fromWire(row.medium),
        quantity: 0,
        rating: rating,
        playCount: row.playCount,
        playAgain: playAgain,
        favorite: favorite,
        comment: comment,
        lastPlayed: row.lastPlayed,
        lastUpdated: row.lastUpdated,
        deletedAt: row.deletedAt ?? removedAt,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
      ),
      copies: const [],
    );
  }

  /// Stores on [row] what a discard's replay of the ops still queued leaves
  /// ([replayed]): the entry's values, dirty, and its copies with their
  /// marks. The recorded copy of the server's entry is left as it is stored.
  ///
  /// The row is stamped [at] when given, and keeps its stamp otherwise. So
  /// does a tombstone it already has, and a mark a copy already carries: a
  /// discard that changes nothing the row shows leaves it exactly as it is.
  Future<void> _storeReplayed(
    GameCollectionsTableData row,
    CollectionEntrySnapshot replayed, {
    required bool isLocalOnly,
    required DateTime? at,
  }) async {
    final entry = replayed.entry;
    final marks = {
      for (final stored in await _copies.ofEntry(row.id))
        stored.id: ?stored.removedAt,
    };
    await (_db.update(
      _db.gameCollectionsTable,
    )..where((t) => t.id.equals(row.id))).write(
      GameCollectionsTableCompanion(
        quantity: Value(entry.quantity),
        rating: Value(entry.rating),
        playCount: Value(entry.playCount),
        playAgain: Value(entry.playAgain),
        favorite: Value(entry.favorite),
        comment: Value(entry.comment),
        lastPlayed: Value(entry.lastPlayed),
        lastUpdated: Value(entry.lastUpdated),
        deletedAt: Value(
          entry.isDeleted ? row.deletedAt ?? entry.deletedAt : null,
        ),
        isDirty: const Value(true),
        isLocalOnly: Value(isLocalOnly),
        updatedAt: at == null ? const Value.absent() : Value(at),
      ),
    );
    await _copies.replaceAllReplayed(row.id, [
      for (final copy in replayed.copies)
        if (copy.removedAt != null && marks[copy.id] != null)
          copy.copyWith(removedAt: marks[copy.id])
        else
          copy,
    ]);
  }

  /// Whether discarding [op] takes every op queued after it for the entry
  /// ([later]) with it, because they all assumed it (#190, #1134). It is read
  /// off the stored [row] and the queue: no op records what it found when it
  /// was queued.
  ///
  /// **No op that an acknowledgement moved past does** ([isShown] is false):
  /// the row shows nothing of it, so nothing queued since assumed it. A
  /// removal the server refused, under a game added again since, goes alone,
  /// and so does an add that was refused, under an entry removed and added
  /// again since. With no row left there is nothing to go by, and the rules
  /// below stand.
  ///
  /// For an op the row shows:
  ///
  /// - **An entry removal** does: what follows it is a re-add and what was
  ///   done to that. It leaves the entry removed, and the one local write a
  ///   removed entry accepts is an entry add. So the op queued right after it
  ///   is an entry add that creates, or nothing is queued after it and the
  ///   row is removed. This needs no history, so it also holds where
  ///   [isShown] is wrong: on a row that recorded no copy of the server's
  ///   (#548), once the queue has purged the op delivered last
  ///   ([_movedPast]).
  ///
  ///   A removal followed by anything else, or by nothing with the entry in
  ///   the collection, goes alone. It was moved past, with one exception: the
  ///   answer to an op queued before it, arriving after the ops queued since,
  ///   replays it over them, and the row shows it again with those ops right
  ///   after it. They were made on the entry in the collection, so they
  ///   still stand without it, and replayed over the copy that answer
  ///   recorded they bring the entry back.
  /// - **An entry add** does while the server has yet to see its entry: the
  ///   ops after it name an entry only it would create. Once the server holds
  ///   the entry (the row is not local-only: an op queued after the add was
  ///   acknowledged first and found it live), the add would change nothing
  ///   there but a rating or comment, and the ops after it stand without it.
  ///   An add an earlier version queued to raise a quantity keeps the rule it
  ///   was queued under.
  /// - **A copy removal**, **a copy add** and **an update** never do. A copy
  ///   removal that took the last copy is no exception: the game added again
  ///   after it stands by its own add, whose answer stores whatever the
  ///   server then holds.
  static bool _takesLaterOps(
    SyncOperation op, {
    required GameCollectionsTableData? row,
    required bool isShown,
    required List<SyncQueueEntry> later,
  }) => switch (op) {
    RemoveFromCollectionOperation() =>
      row == null ||
          (isShown &&
              (later.isEmpty
                  ? row.deletedAt != null
                  : _createsEntry(later.first.operation))),
    AddToCollectionOperation() =>
      row == null || (isShown && (!_createsEntry(op) || row.isLocalOnly)),
    RemoveCopyOperation() ||
    AddCopyOperation() ||
    UpdateCollectionOperation() ||
    SetCollectionSharingOperation() ||
    ExcludeGameOperation() ||
    RestoreExcludedGameOperation() ||
    CreateHouseholdOperation() ||
    CreateEventOperation() => false,
  };

  /// Undoes [op] on [row] as it stands and nothing else, and returns what is
  /// left of the row to store. Only for a row with no copy of the server's to
  /// go back to ([_discard], #548). [later] is every op that was queued after
  /// it, the ones going with it included; [kept] is the ops that stay.
  /// [shown] is the ops the stored row shows: an op an acknowledgement moved
  /// past is not one, and its copy removal left no mark.
  ///
  /// A copy is marked only by a removal of its own that the row shows, which
  /// took it off the quantity. An entry removal marks none: a removed entry
  /// hides its copies. So the quantity is always the unmarked copies stored,
  /// and any the entry counts beyond them, and it moves here exactly with
  /// the copies:
  ///
  /// - **An add** takes its copy off when the copy is stored and unmarked.
  ///   Marked, a removal of its own had taken it off already. The copy is not
  ///   stored when the add was stuck behind an acknowledged op, whose replay
  ///   left it out, nor for an entry add the server made nothing of. An entry
  ///   left owning nothing is left removed, as the removals still queued for
  ///   its other copies will leave it.
  /// - **A copy removal** puts its copy back when the copy is stored and
  ///   marked, unless the row shows another removal of the same copy still
  ///   queued: then the mark is that one's. The copy is owned again, and an
  ///   entry the removals of its copies had emptied is back with it. When an
  ///   entry removal is queued after it, the entry stays removed, counting
  ///   the copy for that removal's discard to bring back.
  /// - **A copy removal whose copy is not stored**, on an entry removed here
  ///   that the server holds: if the row shows no other removal still queued,
  ///   this one was all that kept the entry removed, so the entry is back.
  ///   Its copies went with a re-add discarded since. They show again when
  ///   its ops settle, or at the next full read once nothing is queued for
  ///   it. A removal the row does not show keeps nothing removed.
  ///
  ///   An entry the server holds is only ever removed here by a removal the
  ///   row shows. So when this one is not shown, another is, and it changes
  ///   nothing.
  /// - **An update** leaves the values it set (#190).
  Future<_Undone> _undoAlone(
    SyncOperation op,
    GameCollectionsTableData row, {
    required List<SyncQueueEntry> later,
    required List<SyncQueueEntry> kept,
    required Set<String> shown,
    required DateTime now,
  }) async {
    final keptShown = [
      for (final queuedOp in kept)
        if (shown.contains(queuedOp.id)) queuedOp.operation,
    ];
    var quantity = row.quantity;
    var deletedAt = row.deletedAt;
    switch (op) {
      case AddCopyOperation() || AddToCollectionOperation():
        final copyId = op.madeCopyId;
        if (copyId == null) break;
        final copy = await _copies.find(entryId: row.id, copyId: copyId);
        if (copy == null) break;
        await _copies.delete(entryId: row.id, copyId: copyId);
        if (copy.removedAt == null) quantity--;
        if (quantity <= 0) {
          quantity = 0;
          deletedAt ??= now;
        }
      case RemoveCopyOperation(:final copyId):
        final copy = await _copies.find(entryId: row.id, copyId: copyId);
        if (copy?.removedAt != null) {
          if (keptShown.any((queued) => _removes(queued, copyId))) break;
          await _copies.unmark(copyId);
          quantity++;
          final removedOutright = later.any(
            (queuedOp) => queuedOp.operation is RemoveFromCollectionOperation,
          );
          if (!removedOutright) deletedAt = null;
        } else if (copy == null &&
            row.deletedAt != null &&
            !row.isLocalOnly &&
            !keptShown.any(_removesAny)) {
          quantity = math.max(1, quantity);
          deletedAt = null;
        }
      case UpdateCollectionOperation() ||
          RemoveFromCollectionOperation() ||
          SetCollectionSharingOperation() ||
          ExcludeGameOperation() ||
          RestoreExcludedGameOperation() ||
          CreateHouseholdOperation() ||
          CreateEventOperation():
        break;
    }
    return (
      quantity: quantity,
      deletedAt: deletedAt,
      isLocalOnly: row.isLocalOnly,
    );
  }

  /// Undoes [op] on [row] as it stands with every op queued after it
  /// ([doomed]), and returns what is left of the row to store: the entry as
  /// it was before [op], as far as the ops still queued ([kept], which are
  /// [earlier]) and the stored copies say. Only for a row with no copy of the
  /// server's to go back to ([_discard], #548).
  ///
  /// ## Whether it is removed
  ///
  /// A removal undone brings the entry back. An entry add undone leaves it
  /// as the op queued before it left it. Only the ops the stored row shows
  /// ([shown]) count for that: one an acknowledgement moved past did not
  /// shape the entry the add was queued over.
  ///
  /// - **A removal still queued**, of the entry or of a copy: back to that
  ///   removal's tombstone. A copy removal counts as an entry removal does:
  ///   the entry was removed when the add was queued, and no other op queued
  ///   could have removed it.
  /// - **An entry add still queued that creates the entry**: the entry stays
  ///   that add's. The discarded one found it there, as an add an earlier
  ///   version queued to raise a quantity did.
  /// - **Neither**: the add created the entry, or revived it from a removal
  ///   the server has confirmed. The server holds no such entry, so it is
  ///   left removed and local-only, for the caller to delete unless a copy
  ///   add queued before still holds it.
  ///
  /// ## The copies and the quantity
  ///
  /// The copies the discarded adds made here are deleted, and the copies the
  /// discarded removals marked are owned again. The quantity follows them:
  /// each deleted copy that was unmarked comes off, and each copy unmarked
  /// goes back on. A live entry never counts none: the copies a discarded
  /// re-add had replaced are not stored any more. They show again when its
  /// ops settle, or at the next full read once nothing is queued for it.
  ///
  /// ## Whether the server has yet to see it
  ///
  /// The row is local-only afterwards if it was, unless that came from an
  /// entry add now discarded with no entry add left to create the entry: then
  /// the server holds the entry, as it did before the removal that add
  /// followed.
  Future<_Undone> _undoWithLaterOps(
    SyncOperation op,
    GameCollectionsTableData row, {
    required List<SyncQueueEntry> earlier,
    required List<SyncQueueEntry> doomed,
    required List<SyncQueueEntry> kept,
    required Set<String> shown,
    required DateTime now,
  }) async {
    final revived =
        _createsEntry(op) ||
        doomed.any((queuedOp) => _createsEntry(queuedOp.operation));
    var isLocalOnly =
        row.isLocalOnly &&
        (!revived || kept.any((queuedOp) => _createsEntry(queuedOp.operation)));
    var removed = false;
    if (_createsEntry(op)) {
      final before = earlier
          .where((queuedOp) => shown.contains(queuedOp.id))
          .map((queuedOp) => queuedOp.operation)
          .where((queued) => _createsEntry(queued) || _removesAny(queued))
          .lastOrNull;
      if (before == null) {
        removed = true;
        isLocalOnly = row.isLocalOnly;
      } else if (_removesAny(before)) {
        removed = true;
      }
    }

    final keptCopies = {
      for (final queuedOp in kept) ?queuedOp.operation.madeCopyId,
    };
    // A removal the row does not show left no mark: one on its copy is a
    // discarded removal's.
    final keptRemovals = {
      for (final queuedOp in kept)
        if (shown.contains(queuedOp.id))
          if (queuedOp.operation case RemoveCopyOperation(:final copyId))
            copyId,
    };
    var quantity = row.quantity;
    for (final copy in await _copies.ofEntry(row.id)) {
      final marked = copy.removedAt != null;
      if (copy.isLocalOnly && !keptCopies.contains(copy.id)) {
        // Made by an add that is going.
        if (!marked) quantity--;
      } else if (marked && !keptRemovals.contains(copy.id)) {
        // Marked by a copy removal that is going.
        quantity++;
      }
    }
    await _copies.deleteLocalExcept(row.id, keptCopies);
    await _copies.unmarkAllExcept(row.id, keptRemovals);
    return (
      quantity: math.max(removed ? 0 : 1, quantity),
      deletedAt: removed ? now : null,
      isLocalOnly: isLocalOnly,
    );
  }

  /// Deletes [row] with its copies, and has the open transaction end the
  /// records it held ([_releasePurged], #469).
  Future<void> _deleteRow(GameCollectionsTableData row) async {
    await (_db.delete(
      _db.gameCollectionsTable,
    )..where((t) => t.id.equals(row.id))).go();
    _released!.add(row.platformGameId);
  }

  /// Deletes [row], an entry the server has yet to see, and ends the records
  /// it held (#469). Its copies go with it.
  ///
  /// The removal mark moves, so the next read is a full one. The server may
  /// hold the entry after all: under another id, in a copy recorded on this
  /// row that goes with it, or with none recorded, on a row from before rows
  /// recorded any (#548). A read of what changed since the last one would
  /// not bring it.
  Future<void> _deleteUnseen(GameCollectionsTableData row) async {
    await _deleteRow(row);
    _mark++;
  }

  /// The exclusions and restores of the entry [collectionId] still queued
  /// after the queue entry [syncQueueId], in queue order (#493).
  Future<List<SyncQueueEntry>> _exclusionsAfter(
    String collectionId,
    String syncQueueId,
  ) async {
    final lane = await _syncQueue.getOutstandingOpsFor(
      collectionId,
      including: syncQueueId,
    );
    final at = lane.indexWhere((queued) => queued.id == syncQueueId);
    return [
      for (final queued in lane.skip(at + 1))
        if (!queued.operation.changesEntry) queued,
    ];
  }

  /// Throws [StateError] when one of [ops], which a discard would delete, is
  /// being sent: its acknowledgement would bring back what the discard undoes.
  static void _checkNoneSent(Iterable<SyncQueueEntry> ops) {
    if (ops.any((queuedOp) => queuedOp.status == SyncStatus.inProgress)) {
      throw StateError(
        'An op this discard would delete with it is being sent; discard it '
        'once that settles',
      );
    }
  }

  /// Sets each excluded game of the entry [collectionId] that the discarded
  /// exclusions [unexcluded] changed to what the ones still queued leave of
  /// it (#493), as a discard of those exclusions would.
  Future<void> _reflectExclusions(
    String collectionId,
    List<SyncQueueEntry> unexcluded,
  ) async {
    final households = ExcludedGamesDao.householdsOf([
      for (final queued in unexcluded) queued.operation,
    ]);
    for (final householdId in households) {
      await _excluded.reflectQueued(householdId, collectionId);
    }
  }

  /// Discards every exclusion and restore still queued for the entry
  /// [collectionId], and deletes its excluded games, for an entry that is
  /// gone from this device (#493). Throws [StateError] while one of those
  /// ops is being sent, which rolls back the caller's transaction.
  Future<void> _dropExclusions(String collectionId) async {
    final exclusions = [
      for (final queued in await _syncQueue.getOutstandingOpsFor(collectionId))
        if (!queued.operation.changesEntry) queued,
    ];
    _checkNoneSent(exclusions);
    for (final queued in exclusions) {
      await _syncQueue.discard(queued.id);
    }
    await _excluded.dropEntry(collectionId);
  }

  /// Whether [op] is a removal of the copy [copyId].
  static bool _removes(SyncOperation op, String copyId) =>
      op is RemoveCopyOperation && op.copyId == copyId;

  /// Whether [op] is a removal, of the entry or of one of its copies.
  static bool _removesAny(SyncOperation op) =>
      op is RemoveFromCollectionOperation || op is RemoveCopyOperation;

  /// Whether [op], once sent, makes the server own its entry: an entry add
  /// that creates or revives, or a copy add, which acquires again an entry
  /// that was removed.
  ///
  /// One that made its copy before its answer was lost acquires nothing again
  /// under its key. An entry add that found the entry owned made none: it
  /// keeps no key there, and does acquire an entry removed since. Nothing
  /// stored tells either from one that never arrived, so each counts, and its
  /// answer settles the entry whichever it was.
  ///
  /// While one is queued for an entry, the entry's row is kept, removed or
  /// not: the add's answer is stored over it ([_settleRemoved]).
  static bool _acquires(SyncOperation? op) =>
      op is AddCopyOperation || (op != null && _createsEntry(op));

  /// Whether [op] puts the entry on the server by itself: an entry add that
  /// created it or revived it from a removal, rather than one an earlier
  /// version queued to raise its quantity.
  ///
  /// A copy add is not one, though it acquires again an entry removed on
  /// another device ([_acquires]). An entry add always finds or makes its
  /// entry; whether a copy add revives one depends on what the server holds.
  static bool _createsEntry(SyncOperation op) =>
      op is AddToCollectionOperation && op.raised != true;

  @override
  Future<String?> titleOf(String collectionId) async {
    checkNotDisposed();
    final entries = _db.gameCollectionsTable;
    final platformGames = _db.platformGamesTable;
    final games = _db.gamesTable;
    // Inner joins, as the list query's: both parents are enforced keys.
    final row =
        await (_db.selectOnly(entries).join([
                innerJoin(
                  platformGames,
                  platformGames.id.equalsExp(entries.platformGameId),
                  useColumns: false,
                ),
                innerJoin(
                  games,
                  games.id.equalsExp(platformGames.gameId),
                  useColumns: false,
                ),
              ])
              ..addColumns([games.title])
              ..where(
                entries.id.equals(collectionId) &
                    entries.userId.equals(_userId),
              ))
            .getSingleOrNull();
    return row?.read(games.title);
  }

  /// The ops still queued for the entry [collectionId], placed against the
  /// op being [acknowledged] (#429). Runs inside the caller's transaction.
  ///
  /// "Still queued" is every op for the entry that isn't completed,
  /// claimed and exhausted ones included. The remap in
  /// [_moveQueueToServerId] has already moved all of them to the server id,
  /// so they are found by it on this acknowledgement and on every later one.
  ///
  /// `later` is the ops to replay: only the ones queued **after** the
  /// acknowledged op. The server's answer already reflects the acknowledged
  /// op, so an older op still outstanding (an exhausted one, say) would put
  /// back a value the newer change replaced. An older op still keeps the row
  /// dirty (it is in `outstanding`): the change it carries never reached the
  /// server. Its
  /// change stops showing, though, even where the newer one didn't touch it:
  /// an exhausted rating edit is gone from the row once a later comment edit
  /// is acknowledged, the copy of an exhausted copy add is no longer in the
  /// entry, and a copy whose removal is exhausted is owned again. Those are
  /// not replayed (#190): the row shows what the server holds until the
  /// stuck op is retried or discarded.
  ///
  /// The lookup returns the acknowledged op even once completed, so a second
  /// delivery's acknowledgement, after the first completed it, still places
  /// it. When it can't be placed (the caller didn't name it, or it was
  /// purged or discarded), `acknowledged` is null, its position is unknown,
  /// and every outstanding op is in `later`.
  ///
  /// Only the ops that change the entry are listed (`changesEntry`). An
  /// exclusion of it from a household, or putting one back, waits in its
  /// lane, but changes nothing the row holds (#493): it is not replayed, it
  /// doesn't keep the row dirty, and a discard doesn't count it as an op
  /// queued after another.
  Future<_Behind> _queuedBehind(
    String collectionId, {
    required String? acknowledged,
  }) async {
    final outstanding = [
      for (final queued in await _syncQueue.getOutstandingOpsFor(
        collectionId,
        including: acknowledged,
      ))
        if (queued.operation.changesEntry) queued,
    ];
    final at = outstanding.indexWhere((queued) => queued.id == acknowledged);
    return (
      acknowledged: at < 0 ? null : outstanding[at],
      outstanding: [
        ...outstanding.take(at < 0 ? 0 : at),
        ...outstanding.skip(at + 1),
      ],
      later: outstanding.sublist(at + 1),
    );
  }

  /// Settles what an add's acknowledgement says of the copy it made here
  /// (#1134). Runs inside the caller's transaction, after the entry's ops are
  /// under [collectionId] and before they are replayed.
  ///
  /// The server's copy, when it made one, takes the local copy's place: it is
  /// in the acknowledged snapshot, and the local row is not stored again.
  /// Removals queued against the local copy are rewritten to name it, so none
  /// is sent under an id the server never had, and the move is kept for
  /// [reconciledCopyId] once the transaction commits.
  ///
  /// With no server copy, made or still owned, there is nothing for those
  /// removals to remove. They are completed here, unsent, so the replay does
  /// not count them.
  Future<void> _moveCopy(String collectionId, CopyMove move) async {
    final (:localId, :serverId) = move;
    if (serverId == null) {
      await _syncQueue.completeCopyRemovals(
        collectionId: collectionId,
        copyId: localId,
      );
    } else if (serverId != localId) {
      await _syncQueue.remapCopyId(
        collectionId: collectionId,
        localId: localId,
        serverId: serverId,
      );
      _movingCopies![localId] = serverId;
    }
  }

  /// Also moves the mark for an entry a read found owned and left to an add
  /// ([_leftToAdd]), once that add can no longer be sent by itself, or is gone
  /// with the row it held, as by another tab's discard. The queue and the row
  /// show both, whichever tab they happened in. Once for each such read.
  ///
  /// A discard through another instance over this database, such as another
  /// browser tab's, moves no mark here when it writes the row back from the
  /// copy the row recorded (#548): that leaves nothing for a read to restore.
  /// One that had no copy to go by settles the row clean and stamped
  /// [_olderThanAnyServerCopy], and moves only its own instance's mark. That
  /// instance may close before its next read, so a row stamped so moves the
  /// mark here too.
  ///
  /// Such a row is counted once, until a merge sees its server copy. The pass
  /// after the mark moves reads everything, so it sees the copy of every row
  /// the server holds and rewrites it. A row stamped again after that is a
  /// later discard, and moves the mark again.
  @override
  Future<int> removalMark() async {
    checkNotDisposed();
    final t = _db.gameCollectionsTable;
    final rows =
        await (_db.selectOnly(t)
              ..addColumns([t.id])
              ..where(
                t.userId.equals(_userId) &
                    t.isDirty.equals(false) &
                    t.isLocalOnly.equals(false) &
                    t.updatedAt.equals(_olderThanAnyServerCopy),
              ))
            .get();
    final awaiting = {for (final row in rows) row.read(t.id)!};
    if (!_counted.containsAll(awaiting)) _mark++;
    _counted = awaiting;
    for (final id in _leftToAdd.toList()) {
      final row = await _anyRow(id);
      if (row != null && row.isLocalOnly) {
        // Live again, the game was added once more here: it hides nothing,
        // until that copy is removed too.
        if (row.deletedAt == null || await _anAddGoesOut(id)) continue;
      }
      _leftToAdd.remove(id);
      // Confirmed, the add's answer brought the entry, or a discard of the
      // add went back to the copy the read recorded.
      if (row == null || row.isLocalOnly) _mark++;
    }
    return _mark;
  }

  /// Merges server entries no local mutation asked for (#259).
  ///
  /// The checks and the writes share one transaction, so a local edit
  /// cannot land between "no row is dirty" and the upsert that would
  /// overwrite it. See the interface doc for the
  /// cases the check covers. A row it keeps still takes the entry as its
  /// record of the server's copy ([_recordServerCopy], #548).
  ///
  /// The copies stored for the page's entries are read once, ahead of the
  /// writes (#1134), so an entry whose copies come back as they are stored
  /// costs no statement of its own, and wakes no watcher of the copies.
  @override
  Future<void> mergeFromServer(
    List<CollectionEntrySnapshot> snapshots, {
    required int removalsSince,
  }) async {
    checkNotDisposed();
    for (final snapshot in snapshots) {
      _checkServerEntryUser(snapshot.entry, caller: 'mergeFromServer');
    }
    if (snapshots.isEmpty) return;
    // Seen, whether or not the merge writes it. A row it keeps stamped is
    // counted again, at a cost of one more full read.
    _counted.removeAll(snapshots.map((snapshot) => snapshot.entry.id));

    return _purgingTransaction(() async {
      final stored = await _copies.ofEntries([
        for (final snapshot in snapshots)
          if (snapshot.entry.deletedAt == null) snapshot.entry.id,
      ]);
      // An id the list names twice is read again the second time: the first
      // write is not in [stored]. Nor is a purge, which takes the copies of
      // every row of its triplet, under whatever id.
      final written = <String>{};
      var purged = false;
      for (final snapshot in snapshots) {
        final serverEntry = snapshot.entry;
        // Read once for both checks: a reacquire that returns false wrote
        // nothing.
        final rows = await _rowsAt(serverEntry);
        if (await _reacquire(
          snapshot,
          rows: rows,
          removalsSince: removalsSince,
        )) {
          written.add(serverEntry.id);
          continue;
        }
        if (_localRowWins(serverEntry, rows)) {
          await _recordServerCopy(
            snapshot,
            rows: rows,
            removalsSince: removalsSince,
          );
          continue;
        }
        if (_removedSince(serverEntry, removalsSince)) continue;
        await _writeServerEntry(
          snapshot,
          stored: written.add(serverEntry.id) && !purged
              ? stored[serverEntry.id] ?? const []
              : null,
        );
        purged = purged || serverEntry.deletedAt != null;
      }
      // The page's summaries gave the user a record on every platform game
      // it names, including one whose copy was skipped above for a removal
      // confirmed since the read. A platform game the user has no entry on
      // by now ends that record too.
      _released!.addAll(
        snapshots.map((snapshot) => snapshot.entry.platformGameId),
      );
      // After the whole page: a live entry later in it may hold a platform
      // game an earlier tombstone purged.
      await _releasePurged();
    });
  }

  /// Writes [snapshot] over a removed row kept for a stuck add, then replays
  /// the ops still queued for it (#1134). Returns false, writing nothing, for
  /// any other row, and for a server tombstone or a removal confirmed since
  /// the read.
  ///
  /// The server confirmed the entry removed, and [_settleRemoved] kept the
  /// row, local-only, for an add still queued. A read that finds the entry
  /// live was made after that (a read made before is skipped as one for a
  /// removal confirmed since, or, when another tab confirmed it, as one older
  /// than the copy the row recorded), so the entry was acquired again, on
  /// another device or by one of this one's adds. Left alone, the row would
  /// hide a game the user owns until that add is retried or discarded. Only
  /// when it is the triplet's one row.
  ///
  /// While an add for it is still to be sent ([_anAddGoesOut]), the row is
  /// left to it, as any local-only row is: that add's answer is newer than
  /// the read, and says which copy it made. Stored before it, the read would
  /// show a game the user removed. The entry is noted in [_leftToAdd], for
  /// the read not to be lost, and the caller records the read on the row
  /// ([_recordServerCopy]), for a discard of that add to go back to.
  ///
  /// A row removed here, then added and removed again before any of it
  /// was sent, is removed and local-only as well. With that add stuck, the
  /// same replay over the same entry leaves it as it is.
  ///
  /// The ops the copy the row recorded superseded stay out of the replay
  /// (#548): the read is later than the answer that put them behind it. So
  /// an op stuck before a removal the server confirmed is still not shown.
  /// With no copy recorded, the ones the op delivered last moved past stay
  /// out ([_movedPast]).
  ///
  /// [rows] is what [_rowsAt] finds for the entry.
  Future<bool> _reacquire(
    CollectionEntrySnapshot snapshot, {
    required List<GameCollectionsTableData> rows,
    required int removalsSince,
  }) async {
    final serverEntry = snapshot.entry;
    if (serverEntry.deletedAt != null) return false;
    if (_removedSince(serverEntry, removalsSince)) return false;
    final keptForAnAdd =
        rows.isNotEmpty &&
        rows.every(
          (row) =>
              row.id == serverEntry.id &&
              row.deletedAt != null &&
              row.isLocalOnly,
        );
    if (!keptForAnAdd) return false;
    // A read older than the copy the row recorded was made before it: before
    // a removal another tab confirmed, which its own count doesn't skip. The
    // caller then drops it as stale ([_recordServerCopy]).
    final recorded = CollectionServerCopy.decode(rows.single.serverCopy);
    if (recorded != null &&
        recorded.snapshot.entry.id == serverEntry.id &&
        recorded.snapshot.entry.updatedAt.isAfter(serverEntry.updatedAt)) {
      return false;
    }
    if (await _anAddGoesOut(serverEntry.id)) {
      _leftToAdd.add(serverEntry.id);
      return false;
    }
    final local = await _moveQueueToServerId(serverEntry);
    final outstanding = await _syncQueue.getOutstandingOpsFor(serverEntry.id);
    final superseded =
        CollectionServerCopy.decode(local?.serverCopy)?.superseded ??
        await _movedPast(serverEntry.id);
    await _storeLive(
      snapshot,
      local: local,
      behind: (
        acknowledged: null,
        outstanding: outstanding,
        later: [
          for (final queued in outstanding)
            if (!superseded.contains(queued.id)) queued,
        ],
      ),
    );
    return true;
  }

  /// Whether an add that would acquire the local-only entry [collectionId]
  /// ([_acquires]) is still going to be sent without anyone retrying or
  /// discarding a change by hand.
  ///
  /// One that is stuck is not, and neither is one that waits behind a stuck
  /// one, by the order the sender and the drain keep ([CollectionOpOrder]).
  Future<bool> _anAddGoesOut(String collectionId) async =>
      CollectionOpOrder.anyGoesOut(
        await _syncQueue.getOutstandingOpsFor(collectionId),
        localOnly: true,
        wanted: _acquires,
      );

  /// Counts a confirmed removal of the triplet, for [mergeFromServer]'s
  /// `removalsSince`.
  ///
  /// Called inside the confirming transaction, after its last write. A
  /// merge's transaction then either runs before this one, while the row
  /// is still dirty, or after it commits, and finds the count.
  void _countRemoval({
    required String platformGameId,
    required String wireMedium,
  }) {
    _removedAt[(platformGameId, wireMedium)] = ++_mark;
  }

  /// Whether [serverEntry] is a live copy of a triplet this instance
  /// confirmed removed after [removalsSince] was read.
  bool _removedSince(GameCollection serverEntry, int removalsSince) {
    if (serverEntry.deletedAt != null) return false;
    final removedAt =
        _removedAt[(serverEntry.platformGameId, serverEntry.medium.toWire())];
    return removedAt != null && removedAt > removalsSince;
  }

  /// Throws [StateError] when [serverEntry] belongs to another user.
  void _checkServerEntryUser(
    GameCollection serverEntry, {
    required String caller,
  }) {
    if (serverEntry.userId != _userId) {
      throw StateError(
        '$caller received an entry for userId '
        '"${serverEntry.userId}" but this repository is scoped to '
        '"$_userId". Server response routing is misconfigured.',
      );
    }
  }

  /// The rows standing where [serverEntry] would land: the one with its id,
  /// and every row for its triplet, tombstones included.
  ///
  /// The whole triplet rather than only the canonical row: the tombstone
  /// purge deletes every row for the triplet, so a dirty tombstone behind a
  /// clean live row would otherwise be purged along with it.
  Future<List<GameCollectionsTableData>> _rowsAt(GameCollection serverEntry) =>
      (_db.select(_db.gameCollectionsTable)..where(
            (t) =>
                t.userId.equals(_userId) &
                (t.id.equals(serverEntry.id) |
                    (t.platformGameId.equals(serverEntry.platformGameId) &
                        t.medium.equals(serverEntry.medium.toWire()))),
          ))
          .get();

  /// Whether one of [rows], the rows standing where [serverEntry] would land
  /// ([_rowsAt]), must be kept: one that is dirty or local-only, or that is
  /// clean and holds a copy the server stamped later than [serverEntry].
  ///
  /// The `updatedAt` comparison is sound only for a clean row, whose
  /// stamp is the server's: [_writeServerEntry] is the one write that
  /// clears the flags, and it stores the server's `updatedAt`. An online
  /// copy edit moves it on to the earliest the server can have stamped the
  /// edit ([writeOwnedCopy]), which a read made after the edit is stamped no
  /// earlier than. A dirty row's stamp is the local clock's, but a dirty row
  /// is kept anyway.
  static bool _localRowWins(
    GameCollection serverEntry,
    List<GameCollectionsTableData> rows,
  ) => rows.any(
    (row) =>
        row.isDirty ||
        row.isLocalOnly ||
        row.updatedAt.isAfter(serverEntry.updatedAt),
  );

  /// Records [snapshot], keys included, as the server's copy of its entry on
  /// the row the queue owns, for a discard to go back to (#548): for a merge
  /// that [_localRowWins] keeps from writing the entry. Only that column is
  /// written. The row's values, flags and copies stay the queue's. Runs
  /// inside the caller's transaction.
  ///
  /// The row is the one under the entry's id, or else the triplet's canonical
  /// row ([_findCanonicalRow]). So an add the server has yet to confirm, under
  /// its own id, records the copy the server holds under the server's.
  ///
  /// Nothing is recorded:
  /// - on a clean row, one kept for a newer stamp: it is the server's copy;
  /// - for a live entry of a removal confirmed since the read
  ///   ([_removedSince]), which a discard would bring back;
  /// - over a copy the server stamped later, one an online copy edit was
  ///   written into included ([_withValuesOf]). An equal stamp records, as
  ///   one writes over a clean row;
  /// - over a recorded copy that won't decode, perhaps a newer build's, which
  ///   the discard falls back on;
  /// - when the copy comes back as it is recorded, since the table's
  ///   watchers re-run on every write.
  ///
  /// The ops the recorded copy superseded stay superseded: a later copy is
  /// later than the answer that put them behind it. A row that recorded none
  /// supersedes the ones the op delivered last for it moved past
  /// ([_movedPast]): a row dirty before rows recorded a copy shows none of
  /// them.
  ///
  /// [rows] is what [_rowsAt] finds for the entry.
  Future<void> _recordServerCopy(
    CollectionEntrySnapshot snapshot, {
    required List<GameCollectionsTableData> rows,
    required int removalsSince,
  }) async {
    final serverEntry = snapshot.entry;
    if (_removedSince(serverEntry, removalsSince)) return;
    final row =
        rows.where((row) => row.id == serverEntry.id).firstOrNull ??
        await _findCanonicalRow(
          platformGameId: serverEntry.platformGameId,
          wireMedium: serverEntry.medium.toWire(),
        );
    if (row == null || !(row.isDirty || row.isLocalOnly)) return;
    final stored = row.serverCopy;
    final recorded = CollectionServerCopy.decode(stored);
    if (stored != null && recorded == null) return;
    if (recorded != null &&
        recorded.snapshot.entry.updatedAt.isAfter(serverEntry.updatedAt)) {
      return;
    }
    final encoded = CollectionServerCopy(
      snapshot: snapshot,
      superseded: recorded?.superseded ?? await _movedPast(row.id),
    ).encode();
    if (encoded == stored) return;
    await (_db.update(_db.gameCollectionsTable)
          ..where((t) => t.id.equals(row.id)))
        .write(GameCollectionsTableCompanion(serverCopy: Value(encoded)));
  }

  /// [find]'s row for [id], or, when it has none, for the id [id]'s entry
  /// moved to, with the id it was found under (#693). The id is [id] when
  /// there is no row and no move.
  ///
  /// For an edit or a removal sent on an add's local id just before its
  /// reconcile commits: drift runs the transactions one at a time, so the
  /// write finds the local row gone. The move is read from
  /// `collection_moves` inside the caller's transaction, not from
  /// [_moves], so it is exact whichever repository or tab recorded it. A
  /// move is looked up only when [find] has no row for the id, and is
  /// followed on through any later move of the id it reached.
  Future<({String id, GameCollectionsTableData? row})> _followingMoves(
    String id,
    Future<GameCollectionsTableData?> Function(String id) find,
  ) async {
    var current = id;
    final seen = {id};
    while (true) {
      final row = await find(current);
      if (row != null) return (id: current, row: row);
      final move = await (_db.select(
        _db.collectionMovesTable,
      )..where((t) => t.localId.equals(current))).getSingleOrNull();
      if (move == null || !seen.add(move.serverId)) {
        return (id: id, row: null);
      }
      current = move.serverId;
    }
  }

  /// Rewrites every op still queued against the local row of
  /// [serverEntry]'s triplet to name the server's id, when the two differ,
  /// and returns that row. Runs inside the caller's transaction, ahead of
  /// every lookup of the entry's ops.
  ///
  /// The schema permits multiple tombstones per triplet, so the row is the
  /// one [_findCanonicalRow] picks, as `addToCollection` does: the live row
  /// if any, else the most recent tombstone, else nothing.
  ///
  /// Without the rewrite an op would be sent with an id the server doesn't
  /// know once the local row is dropped, and the replay would not find it
  /// under the server id (#429).
  ///
  /// The user's excluded games of the entry move with it, in the same
  /// transaction as their queued exclusions (#493). See
  /// [ExcludedGamesDao.moveEntry] for a game the server's id has a row for
  /// already.
  Future<GameCollectionsTableData?> _moveQueueToServerId(
    GameCollection serverEntry,
  ) async {
    final local = await _findCanonicalRow(
      platformGameId: serverEntry.platformGameId,
      wireMedium: serverEntry.medium.toWire(),
    );
    if (local != null && local.id != serverEntry.id) {
      final householdsMoved = ExcludedGamesDao.householdsOf([
        for (final queued in await _syncQueue.getOutstandingOpsFor(local.id))
          queued.operation,
      ]);
      await _syncQueue.remapCollectionId(
        oldCollectionId: local.id,
        newCollectionId: serverEntry.id,
      );
      await _excluded.moveEntry(
        from: local.id,
        to: serverEntry.id,
        householdsMoved: householdsMoved,
      );
    }
    return local;
  }

  /// The write a merge makes: remap on id reassignment, then purge on a
  /// tombstone or store a live entry clean with its copies. No queued op is
  /// looked up or replayed. Runs inside the caller's transaction.
  ///
  /// [stored] is the copies stored for the entry before this write, when the
  /// caller has read them: see [_storeLive].
  Future<void> _writeServerEntry(
    CollectionEntrySnapshot snapshot, {
    List<CollectionCopy>? stored,
  }) async {
    final serverEntry = snapshot.entry;
    final local = await _moveQueueToServerId(serverEntry);
    if (serverEntry.deletedAt != null) {
      await _purgeRemovedTriplet(
        platformGameId: serverEntry.platformGameId,
        wireMedium: serverEntry.medium.toWire(),
      );
      await _settleExclusionsIfGone(serverEntry.id);
    } else {
      await _storeLive(
        snapshot,
        local: local,
        behind: _nothingQueued,
        stored: stored,
      );
    }
  }

  /// Stores the live entry [snapshot] holds, with its copies in place of the
  /// ones stored for it (#1134), under the server's id. Runs inside the
  /// caller's transaction.
  ///
  /// With nothing queued for the entry ([behind]), it is stored clean, as the
  /// server has it. Otherwise the ops queued after the acknowledged one are
  /// replayed over it first ([replayCollectionOps]), and the row is stored
  /// dirty: an op for it has yet to land (#429). The copies are then what the
  /// replay leaves: the server's, the ones the queued adds make, and the
  /// marks of the queued removals. A copy stored before that is in neither is
  /// gone, so no copy outlives the op that made it.
  ///
  /// ## An entry that moves
  ///
  /// [local] is the triplet's row before this write. When its id is not the
  /// server's, the entry moves: the stale row is dropped, and the move is
  /// recorded with it ([_dropMoved]).
  ///
  /// The order is fixed by two constraints. The unique index lets no two
  /// live rows share a triplet, so the stale row is tombstoned before the
  /// server's is written. And a copy is deleted with its entry, so the
  /// copies move to the server's row, which must exist by then, before the
  /// stale row goes.
  ///
  /// [stored] is the copies stored under the server's id before this write,
  /// when the caller has read them. Copies that come back as they are stored
  /// are then not written again. It is ignored for an entry that moves, since
  /// the copies that came with it are not in it.
  ///
  /// ## The server's copy (#548)
  ///
  /// Stored clean, the row records none: it is the server's copy. Stored
  /// dirty, it records [snapshot] as given, keys included, with the ops it
  /// superseded ([_supersededBy]), in place of whatever it recorded before,
  /// unless that is a copy the server stamped later ([_recordingOver]).
  Future<void> _storeLive(
    CollectionEntrySnapshot snapshot, {
    required GameCollectionsTableData? local,
    required _Behind behind,
    List<CollectionCopy>? stored,
  }) async {
    final now = _clock.nowUtc();
    final serverEntry = snapshot.entry.copyWith(
      isDirty: false,
      isLocalOnly: false,
    );
    final replayed = behind.outstanding.isNotEmpty
        ? replayCollectionOps(
            CollectionEntrySnapshot(
              entry: serverEntry,
              copies: snapshot.copies,
            ),
            behind.later,
            now: now,
          )
        : null;
    final entry = replayed == null
        ? serverEntry
        : replayed.entry.copyWith(isDirty: true, updatedAt: now);

    final moves = local != null && local.id != serverEntry.id;
    if (moves && local.deletedAt == null) {
      await (_db.update(_db.gameCollectionsTable)
            ..where((t) => t.id.equals(local.id)))
          .write(GameCollectionsTableCompanion(deletedAt: Value(now)));
    }
    await _db
        .into(_db.gameCollectionsTable)
        .insertOnConflictUpdate(
          _modelToCompanion(
            entry,
            serverCopy: replayed == null
                ? null
                : _recordingOver(local, snapshot, behind: behind),
          ),
        );
    if (moves) {
      await _copies.moveToEntry(from: local.id, to: serverEntry.id);
      await _dropMoved(from: local.id, to: serverEntry.id);
    }

    if (replayed == null) {
      await _copies.replaceAll(
        serverEntry.id,
        snapshot.copies,
        stored: moves ? null : stored,
      );
    } else {
      await _copies.replaceAllReplayed(serverEntry.id, replayed.copies);
    }
  }

  /// What a row [_storeLive] stores dirty records as the server's copy
  /// (#548): [snapshot], with the ops in [behind] it superseded
  /// ([_supersededBy]).
  ///
  /// A copy of the same entry that [local] recorded stays instead when the
  /// server stamped it later: a read merged while this answer waited to be
  /// stored, such as one with another device's change. It supersedes what it
  /// did, and the ops this answer moved past too, which that later copy
  /// counts as well. The row's values are still the replay over [snapshot]:
  /// only a discard goes back to the recorded copy.
  static CollectionServerCopy _recordingOver(
    GameCollectionsTableData? local,
    CollectionEntrySnapshot snapshot, {
    required _Behind behind,
  }) {
    final superseded = _supersededBy(behind);
    final recorded = CollectionServerCopy.decode(local?.serverCopy);
    if (recorded != null &&
        recorded.snapshot.entry.id == snapshot.entry.id &&
        recorded.snapshot.entry.updatedAt.isAfter(snapshot.entry.updatedAt)) {
      return CollectionServerCopy(
        snapshot: recorded.snapshot,
        superseded: {...recorded.superseded, ...superseded},
      );
    }
    return CollectionServerCopy(snapshot: snapshot, superseded: superseded);
  }

  /// Settles a removal of [removed]'s triplet the server has confirmed: the
  /// purge, unless an op still queued holds the entry (#1134). Runs inside
  /// the caller's transaction.
  ///
  /// The server acquires a removed entry again when a copy is added to it,
  /// and an entry add acquires one too, but for an add that made its copy
  /// before the removal ([_acquires]). So an add still queued for the entry
  /// stands, whoever removed it, and the entry ends as the server has it with
  /// the queued ops over it: the ops in [behind] queued after the
  /// acknowledged one are replayed over the removed entry, holding no copy
  /// ([replayCollectionOps]).
  ///
  /// - **They leave it owned**: it is stored live under the server's id,
  ///   local-only and dirty, with only the copies those ops make. The
  ///   acknowledgement of one of its adds stores it clean.
  /// - **They leave it removed, and an add is still queued for it**, among
  ///   them or stuck before the acknowledged op: it is stored removed,
  ///   local-only and dirty, with the copies the replay leaves marked. That
  ///   add's answer is stored over this row. Purging the row instead would
  ///   end the user's record on the game (#469), prune the game from the
  ///   cache, and leave that answer no game to be stored under. It would also
  ///   leave the add no title to be listed by. The row ends with the add:
  ///   acknowledged, it is stored as the server has it, or purged here if the
  ///   entry is removed again and no other add is queued; discarded, it is
  ///   deleted ([discardQueuedOp]).
  /// - **They leave it removed, and nothing queued would acquire it**: the
  ///   purge stands. A live row the purge spared is deleted with it when the
  ///   op acknowledged is itself an add: that add was what held the row, and
  ///   it has landed on an entry that is removed again. The row is under an id
  ///   of its own when the add was a game's first, sent again under its key
  ///   after an answer was lost. Any other acknowledgement leaves a spared
  ///   row as the purge did.
  ///
  /// A row the purge spared under an id of its own, a re-add made after an
  /// earlier purge, moves to the server's id when the entry is stored: its
  /// ops name the server's id since [_moveQueueToServerId], and a row left
  /// under the old one would have no op to settle it.
  ///
  /// ## The server's copy (#548)
  ///
  /// A row stored here records the removed entry the replay started from as
  /// the server's copy, with the ops it superseded ([_supersededBy]). A
  /// spared row moved to the server's id takes that, and one left as it is
  /// records none. So no row keeps a live copy of the entry the server has
  /// removed, for a discard of a re-add to bring back.
  ///
  /// A copy of the same entry the row recorded stays instead when the server
  /// stamped it later ([_recordingOver]): a read that found the entry
  /// acquired again, on another device, merged while this answer was on its
  /// way. The server holds that copy, and a discard of the add goes back to
  /// it. A removal reported done already ([confirmRemoved]) is stamped older
  /// than any copy, so it records its tombstone all the same.
  Future<void> _settleRemoved(GameCollection removed, _Behind behind) async {
    final now = _clock.nowUtc();
    final tombstone = CollectionEntrySnapshot(
      entry: removed.copyWith(quantity: 0, isLocalOnly: false),
      copies: const [],
    );
    final replayed = replayCollectionOps(tombstone, behind.later, now: now);
    final held = behind.outstanding.any(
      (queued) => _acquires(queued.operation),
    );
    final wireMedium = removed.medium.toWire();
    // Read before the purge takes it. A removal reported done already is
    // stamped older than any copy, so it has no stamp to weigh one by.
    final recordedOn =
        removed.updatedAt.isAtSameMomentAs(_olderThanAnyServerCopy)
        ? null
        : await _anyRow(removed.id);
    await _purgeRemovedTriplet(
      platformGameId: removed.platformGameId,
      wireMedium: wireMedium,
    );

    // All the purge leaves of the triplet is a live row the server has yet
    // to see.
    final spared = await _findCanonicalRow(
      platformGameId: removed.platformGameId,
      wireMedium: wireMedium,
    );
    final sparedElsewhere = spared != null && spared.id != removed.id;
    if (!replayed.entry.isDeleted || held) {
      // With no row of the triplet left, the game may be cached no more: a
      // late answer, for an entry purged since. There is nothing to store.
      if (spared == null && !await _isCached(removed.platformGameId)) {
        await _settleExclusionsIfGone(removed.id);
        return;
      }
      if (sparedElsewhere) {
        // Before the upsert: one live row holds the triplet. Its copies go
        // with it, and the replay's take their place under the server's id.
        await _dropMoved(from: spared.id, to: removed.id);
      }
      await _db
          .into(_db.gameCollectionsTable)
          .insertOnConflictUpdate(
            _modelToCompanion(
              replayed.entry.copyWith(
                isDirty: true,
                isLocalOnly: true,
                updatedAt: now,
              ),
              serverCopy: _recordingOver(recordedOn, tombstone, behind: behind),
            ),
          );
      await _copies.replaceAllReplayed(removed.id, replayed.copies);
    } else if (spared != null && _acquires(behind.acknowledged?.operation)) {
      await (_db.delete(
        _db.gameCollectionsTable,
      )..where((t) => t.id.equals(spared.id))).go();
    } else if (spared?.serverCopy != null) {
      // A merge may have recorded the entry live on it.
      await (_db.update(_db.gameCollectionsTable)
            ..where((t) => t.id.equals(spared!.id)))
          .write(const GameCollectionsTableCompanion(serverCopy: Value(null)));
    }
    await _settleExclusionsIfGone(removed.id);
  }

  /// Settles the excluded games of the entry [collectionId] as the server
  /// lists them once it is removed, when a confirmed removal has left no row
  /// under that id (#493, [ExcludedGamesDao.settleEntryRemoved]). A row the
  /// removal kept, for an add still queued, keeps them: that add's answer
  /// brings the entry back, and with it the exclusion the server kept.
  Future<void> _settleExclusionsIfGone(String collectionId) async {
    if (await _anyRow(collectionId) != null) return;
    await _excluded.settleEntryRemoved(collectionId);
  }

  /// The ops still queued for the entry [collectionId] that were queued
  /// before the op delivered for it last
  /// ([SyncQueueRepository.lastDeliveredOpFor]): that op's acknowledgement
  /// moved past them, and the row shows none of them (#190, #548).
  ///
  /// For a row that recorded no copy of the server's, whose ops nothing else
  /// places: one dirty before rows recorded any, or one a discard left stamped
  /// [_olderThanAnyServerCopy] and changed since. None when no op of the
  /// entry's was delivered, as for a fresh add, and none once the one
  /// delivered last is purged.
  Future<Set<String>> _movedPast(String collectionId) async {
    final delivered = await _syncQueue.lastDeliveredOpFor(collectionId);
    if (delivered == null) return const {};
    return _supersededBy(
      await _queuedBehind(collectionId, acknowledged: delivered.id),
    );
  }

  /// The ids of the ops in [behind] that were queued before the acknowledged
  /// one: its answer counts them already, as far as the server took them, and
  /// a replay over it leaves them out (#429). None when that op can't be
  /// placed (#548).
  static Set<String> _supersededBy(_Behind behind) {
    final later = {for (final queued in behind.later) queued.id};
    return {
      for (final queued in behind.outstanding)
        if (!later.contains(queued.id)) queued.id,
    };
  }

  /// Whether the platform game [platformGameId] is in the cache, for an entry
  /// to be stored under.
  Future<bool> _isCached(String platformGameId) async {
    final found =
        await (_db.selectOnly(_db.platformGamesTable)
              ..addColumns([_db.platformGamesTable.id])
              ..where(_db.platformGamesTable.id.equals(platformGameId)))
            .getSingleOrNull();
    return found != null;
  }

  /// Deletes the row [from], whose entry is stored under [to] from now on,
  /// and records the move with the deletion, so no reader finds one without
  /// the other, in this tab or another (#693). A rollback takes both, and a
  /// second move of the same id replaces the record.
  Future<void> _dropMoved({required String from, required String to}) async {
    await (_db.delete(
      _db.gameCollectionsTable,
    )..where((t) => t.id.equals(from))).go();
    await _db
        .into(_db.collectionMovesTable)
        .insertOnConflictUpdate(
          CollectionMovesTableCompanion.insert(localId: from, serverId: to),
        );
    _moving![from] = to;
  }

  /// Deletes what a confirmed removal leaves behind for a triplet: every
  /// tombstone and every server-confirmed live row. A local-only live row is
  /// kept, because it is a re-add the queue has yet to send (see
  /// [reconcileFromServer]'s race). Runs inside the caller's transaction.
  ///
  /// Shared by the two confirmations, a tombstone the server returned and a
  /// removal it reports as already done, so they spare the same rows. The
  /// platform game goes in [_released], for the caller to release once its
  /// other writes are done (#469).
  Future<void> _purgeRemovedTriplet({
    required String platformGameId,
    required String wireMedium,
  }) async {
    await (_db.delete(_db.gameCollectionsTable)..where(
          (t) =>
              t.userId.equals(_userId) &
              t.platformGameId.equals(platformGameId) &
              t.medium.equals(wireMedium) &
              (t.deletedAt.isNotNull() | t.isLocalOnly.equals(false)),
        ))
        .go();
    _released!.add(platformGameId);
  }

  /// Runs [body] in a transaction with [_released] open for the platform
  /// games it purges, and null again however [body] ends (#469). [body]
  /// releases them itself, with [_releasePurged], once its other writes are
  /// done.
  ///
  /// [_moving] is open for the same span. The moves it collects reach
  /// [_moves] only once the transaction commits (#693).
  Future<void> _purgingTransaction(Future<void> Function() body) async {
    final moved = <String, String>{};
    final movedCopies = <String, String>{};
    await _db.transaction(() async {
      _released = {};
      _moving = moved;
      _movingCopies = movedCopies;
      try {
        await body();
        assert(
          _released == null,
          'A purging transaction ended without releasing what it purged',
        );
      } finally {
        _released = null;
        _moving = null;
        _movingCopies = null;
      }
    });
    // So a caller here can ask at once, without waiting on an emission to
    // read the move back.
    _moves.addAll(moved);
    _copyMoves.addAll(movedCopies);
  }

  /// Releases the platform games the open transaction purged (#469), and
  /// closes [_released]. Runs inside the caller's transaction, after its
  /// last write to `game_collections`.
  Future<void> _releasePurged() async {
    final purged = _released!;
    _released = null;
    await _access.releaseCollection(userId: _userId, platformGameIds: purged);
  }

  // ── Streams ────────────────────────────────────────────────────────────────

  @override
  Stream<List<GameCollection>> watchCollection() => untilDisposed(
    () =>
        (_db.select(_db.gameCollectionsTable)
              ..where((t) => t.userId.equals(_userId) & t.deletedAt.isNull()))
            .watch()
            .map((rows) => rows.map(_mapRow).toList()),
  );

  @override
  Stream<List<GameCollection>> watchEntriesForPlatformGames(
    Set<String> platformGameIds,
  ) {
    if (platformGameIds.isEmpty) {
      return untilDisposed(() => Stream.value(const []));
    }

    return untilDisposed(
      () =>
          (_db.select(_db.gameCollectionsTable)
                ..where(
                  (t) =>
                      t.userId.equals(_userId) &
                      t.deletedAt.isNull() &
                      t.platformGameId.isIn(platformGameIds),
                )
                // Collection's own tiebreak, so a game's entries reach the
                // picker in one order wherever it opens, and a re-run of the
                // query reads as no change.
                ..orderBy([(t) => OrderingTerm.asc(t.id)]))
              .watch()
              .map((rows) => rows.map(_mapRow).toList())
              // Drift re-runs the query on every write to the table and
              // emits each result unchecked; this keeps the other
              // platform games' writes from waking a watcher (#708).
              .distinct(listEquals),
    );
  }

  /// One query joining the entry to its platform game and game, so
  /// Drift re-runs it when any of the three tables changes (#259).
  ///
  /// Inner joins: `game_collections.platform_game_id` and
  /// `platform_games.game_id` are enforced foreign keys, so an outer
  /// join would only add a null case that cannot occur.
  @override
  Stream<List<GameCollectionListItem>> watchCollectionListItems() =>
      untilDisposed(() {
        final query = _listItemQuery()
          ..orderBy([
            OrderingTerm.asc(_db.gamesTable.title.collate(Collate.noCase)),
            OrderingTerm.asc(_db.gameCollectionsTable.id),
          ]);

        return query.watch().map(
          (rows) => [for (final row in rows) _mapListItemRow(row)],
        );
      });

  @override
  Stream<GameCollectionListItem?> watchCollectionListItem(String id) =>
      untilDisposed(() {
        final query = _listItemQuery()
          ..where(_db.gameCollectionsTable.id.equals(id));

        return query.watchSingleOrNull().asyncMap((row) async {
          if (row != null) return _mapListItemRow(row);
          await _readMoveOf(id);
          return null;
        });
      });

  /// The query follows the entry's moves itself, where the other watches
  /// leave that to their subscriber: nothing on a copy names its entry's id.
  ///
  /// Drift re-runs it on every write to the copies, the entries or the moves;
  /// the `distinct` keeps the ones that leave these copies as they were from
  /// waking a watcher.
  @override
  Stream<List<CollectionCopy>> watchCopies(String collectionId) =>
      untilDisposed(
        () => _copies
            .watchOwned(userId: _userId, entryId: collectionId)
            .distinct(listEquals),
      );

  @override
  Future<String?> lastCopyCurrency() async {
    checkNotDisposed();
    return _copies.newestCurrency(userId: _userId);
  }

  @override
  String? reconciledCollectionEntryId(String localId) => _moves[localId];

  @override
  String? reconciledCopyId(String localId) => _copyMoves[localId];

  // ── Refresh marker (#771) ──────────────────────────────────────────────────

  @override
  Future<bool> isRefreshConfirmed() async {
    checkNotDisposed();
    final row = await (_db.select(
      _db.collectionRefreshMarkersTable,
    )..where((t) => t.userId.equals(_userId))).getSingleOrNull();
    return row != null;
  }

  /// Stamped from [_clock], as this repository's other writes are. Nothing
  /// reads the time yet; it is there to say when the cache was confirmed.
  @override
  Future<void> recordRefreshConfirmed() async {
    checkNotDisposed();
    await _db
        .into(_db.collectionRefreshMarkersTable)
        .insertOnConflictUpdate(
          CollectionRefreshMarkersTableCompanion.insert(
            userId: _userId,
            confirmedAt: _clock.nowUtc(),
          ),
        );
  }

  /// Reads where [id]'s entry moved, if it has, into [_moves] (#693): after
  /// [watchCollectionListItem] finds no row for [id], and before it delivers
  /// that null.
  ///
  /// A subscriber that asks [reconciledCollectionEntryId] on the null then
  /// finds the move, whichever repository or tab made it: a move commits
  /// with the deletion of its local row, is never removed, and this read
  /// comes after the row's, so it sees at least what that read saw.
  ///
  /// One row, by its key, and only on a null: the table is never pruned, and
  /// only an entry's screen follows a move. The list holds no entry across
  /// one; its next emission simply has the server's row in place of the
  /// local one.
  Future<void> _readMoveOf(String id) async {
    final move = await awaitedOnDispose(
      (_db.select(
        _db.collectionMovesTable,
      )..where((t) => t.localId.equals(id))).getSingleOrNull(),
    );
    if (move != null) _moves[move.localId] = move.serverId;
  }

  /// The join [watchCollectionListItems] and [watchCollectionListItem]
  /// share (#46): the user's live entries with their platform game and
  /// game. Callers add their own filter and order.
  JoinedSelectStatement<HasResultSet, dynamic> _listItemQuery() {
    final entries = _db.gameCollectionsTable;
    final platformGames = _db.platformGamesTable;
    final games = _db.gamesTable;

    return _db.select(entries).join([
      innerJoin(
        platformGames,
        platformGames.id.equalsExp(entries.platformGameId),
      ),
      innerJoin(games, games.id.equalsExp(platformGames.gameId)),
    ])..where(entries.userId.equals(_userId) & entries.deletedAt.isNull());
  }

  GameCollectionListItem _mapListItemRow(TypedResult row) => _mapListItem(
    row.readTable(_db.gameCollectionsTable),
    row.readTable(_db.platformGamesTable),
    row.readTable(_db.gamesTable),
  );

  @override
  Stream<GameCollection?> watchEntry(String id) => untilDisposed(
    () =>
        (_db.select(_db.gameCollectionsTable)..where(
              (t) =>
                  t.id.equals(id) &
                  t.userId.equals(_userId) &
                  t.deletedAt.isNull(),
            ))
            .watchSingleOrNull()
            .map((row) => row == null ? null : _mapRow(row)),
  );

  // ── Helpers ────────────────────────────────────────────────────────────────

  /// Look up the canonical row for a `(_userId, platformGameId,
  /// medium)` triplet. See the class doc for the ordering rationale.
  Future<GameCollectionsTableData?> _findCanonicalRow({
    required String platformGameId,
    required String wireMedium,
  }) async {
    return ((_db.select(_db.gameCollectionsTable)..where(
            (t) =>
                t.userId.equals(_userId) &
                t.platformGameId.equals(platformGameId) &
                t.medium.equals(wireMedium),
          ))
          ..orderBy([
            // Live row first: `deletedAt IS NULL` evaluates to 1 for
            // live rows, 0 for tombstones; DESC ranks 1 ahead of 0.
            (t) => OrderingTerm(
              expression: t.deletedAt.isNull(),
              mode: OrderingMode.desc,
            ),
            // Among tombstones (or as tiebreaker among live rows —
            // there's at most one but the partial index doesn't
            // prevent older orphans from a corrupt state), prefer
            // the most recently touched row, compared as an instant:
            // as ISO-8601 text, `…00.345Z` sorts after `…00.345001Z`
            // (#441).
            (t) => OrderingTerm.desc(t.updatedAt.julianday),
            // Deterministic tiebreaker when multiple rows share the
            // same updatedAt to the millisecond, which is all
            // `JULIANDAY` resolves. Two tombstones produced by a fast
            // addToCollection → removeFromCollection burst on a
            // quick machine can land within one millisecond (the
            // skew clock's monotonic guard can even pin successive
            // calls to an identical instant) — in
            // which case the prior `(deletedAt IS NULL) DESC,
            // updatedAt DESC` ordering would let SQLite pick either
            // row implementation-definedly, so the resurrection path
            // in addToCollection could revive different tombstones
            // across runs. SQLite assigns rowids in insertion order
            // on non-WITHOUT-ROWID tables; `.desc(rowId)` therefore
            // selects the most recently inserted row when updatedAt
            // is identical, which is the consistent extension of
            // "prefer the most recent tombstone" already encoded in
            // the previous term.
            (t) => OrderingTerm.desc(t.rowId),
          ])
          ..limit(1))
        .getSingleOrNull();
  }

  // ── Mappers ────────────────────────────────────────────────────────────────

  GameCollection _mapRow(GameCollectionsTableData row) => GameCollection(
    id: row.id,
    userId: row.userId,
    platformGameId: row.platformGameId,
    medium: GameMedium.fromWire(row.medium),
    quantity: row.quantity,
    rating: row.rating,
    playCount: row.playCount,
    playAgain: row.playAgain,
    favorite: row.favorite,
    comment: row.comment,
    lastPlayed: row.lastPlayed,
    lastUpdated: row.lastUpdated,
    isDirty: row.isDirty,
    isLocalOnly: row.isLocalOnly,
    deletedAt: row.deletedAt,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  );

  GameCollectionListItem _mapListItem(
    GameCollectionsTableData entry,
    PlatformGamesTableData platformGame,
    GamesTableData game,
  ) {
    // The platform game's own players and play time win as a pair when
    // either of its two is set; otherwise the game's pair stands (#715).
    final ownPlayers =
        platformGame.minPlayers != null || platformGame.maxPlayers != null;
    final ownPlayTime =
        platformGame.minPlayTime != null || platformGame.maxPlayTime != null;
    final platformType = platformGame.platformType;

    return GameCollectionListItem(
      entry: _mapRow(entry),
      gameId: game.id,
      title: game.title,
      subtitle: game.subtitle,
      platformName: platformGame.platformName,
      thumbnail:
          platformGame.thumbnail ??
          platformGame.image ??
          game.thumbnail ??
          game.image,
      baseGames: decodeExpansionLinks(game.baseGamesJson),
      contentType: ContentType.fromWire(game.contentType),
      platformType: platformType == null
          ? null
          : PlatformType.fromWire(platformType),
      publishYear: game.publishYear,
      minPlayers: ownPlayers ? platformGame.minPlayers : game.minPlayers,
      maxPlayers: ownPlayers ? platformGame.maxPlayers : game.maxPlayers,
      minPlayTime: ownPlayTime ? platformGame.minPlayTime : game.minPlayTime,
      maxPlayTime: ownPlayTime ? platformGame.maxPlayTime : game.maxPlayTime,
    );
  }

  /// Every column of the row [m] is, for an upsert to leave nothing of the
  /// row it replaces. The model has no field for the server's copy, so the
  /// caller names it, or null for none (#548).
  GameCollectionsTableCompanion _modelToCompanion(
    GameCollection m, {
    required CollectionServerCopy? serverCopy,
  }) => GameCollectionsTableCompanion.insert(
    id: m.id,
    userId: m.userId,
    platformGameId: m.platformGameId,
    medium: m.medium.toWire(),
    quantity: Value(m.quantity),
    rating: Value(m.rating),
    playCount: Value(m.playCount),
    playAgain: Value(m.playAgain),
    favorite: Value(m.favorite),
    comment: Value(m.comment),
    lastPlayed: Value(m.lastPlayed),
    lastUpdated: Value(m.lastUpdated),
    isDirty: Value(m.isDirty),
    isLocalOnly: Value(m.isLocalOnly),
    deletedAt: Value(m.deletedAt),
    serverCopy: Value(serverCopy?.encode()),
    createdAt: m.createdAt,
    updatedAt: m.updatedAt,
  );
}
