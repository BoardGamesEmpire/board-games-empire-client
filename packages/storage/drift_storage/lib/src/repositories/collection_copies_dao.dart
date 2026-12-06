import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:models/domain.dart';

/// The statements over `collection_copies`, and the mapping between its rows
/// and [CollectionCopy] (#1134).
///
/// For `GameCollectionRepositoryImpl`, which decides what each means for the
/// entry. Nothing here moves an entry's quantity, opens a transaction or checks
/// whose entry a copy is of: a caller has found the entry, for its user, in the
/// transaction it calls these in. [watchOwned] and [newestCurrency] are the
/// exceptions and filter by the user themselves.
final class CollectionCopiesDao {
  CollectionCopiesDao(this._db);

  final ServerDatabase _db;

  /// The row with [copyId] under [entryId], one being removed included, or
  /// null when the entry has none.
  Future<CollectionCopiesTableData?> find({
    required String entryId,
    required String copyId,
  }) =>
      (_db.select(_db.collectionCopiesTable)
            ..where((t) => t.id.equals(copyId) & t.entryId.equals(entryId)))
          .getSingleOrNull();

  /// Adds [copy], which the server has yet to see ([CopyDraft.toLocalCopy]),
  /// to [entryId].
  Future<void> insertLocal(String entryId, CollectionCopy copy) =>
      _db.into(_db.collectionCopiesTable).insert(_toCompanion(entryId, copy));

  /// Every copy stored for [entryId], one being removed included, by id.
  Future<List<CollectionCopy>> ofEntry(String entryId) async {
    final rows =
        await (_db.select(_db.collectionCopiesTable)
              ..where((t) => t.entryId.equals(entryId))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return [for (final row in rows) fromRow(row)];
  }

  /// Every copy stored for each of [entryIds], one being removed included, in
  /// one read. An entry with none stored has no key.
  Future<Map<String, List<CollectionCopy>>> ofEntries(
    Iterable<String> entryIds,
  ) async {
    final ids = entryIds.toSet();
    if (ids.isEmpty) return {};
    final rows = await (_db.select(
      _db.collectionCopiesTable,
    )..where((t) => t.entryId.isIn(ids))).get();
    final byEntry = <String, List<CollectionCopy>>{};
    for (final row in rows) {
      byEntry.putIfAbsent(row.entryId, () => []).add(fromRow(row));
    }
    return byEntry;
  }

  /// Puts [copies] in place of every copy stored for [entryId], one being
  /// removed included. Only the owned ones are stored: the table holds no
  /// other. A copy stored under another entry moves to this one.
  ///
  /// [stored], when given, is every copy stored for [entryId] now. If those
  /// are the owned ones of [copies] already, nothing is written, so a read
  /// that brings an entry's copies back unchanged wakes no watcher.
  Future<void> replaceAll(
    String entryId,
    List<CollectionCopy> copies, {
    List<CollectionCopy>? stored,
  }) async {
    final owned = [
      for (final copy in copies)
        if (copy.isOwned) copy,
    ];
    if (stored != null && _holdsExactly(stored, owned)) return;
    await _replace(entryId, owned);
  }

  /// Puts [copies] in place of every copy stored for [entryId], as a replay
  /// of the entry's queued ops leaves them: a copy being removed here is
  /// stored with its mark, and one added here as local-only.
  ///
  /// [copies] holds no copy the server has removed or taken back: a replay
  /// starts from the owned ones, so a `removedAt` in it is this device's own
  /// mark.
  Future<void> replaceAllReplayed(
    String entryId,
    List<CollectionCopy> copies,
  ) => _replace(entryId, copies);

  Future<void> _replace(String entryId, List<CollectionCopy> copies) async {
    await (_db.delete(
      _db.collectionCopiesTable,
    )..where((t) => t.entryId.equals(entryId))).go();
    if (copies.isEmpty) return;
    await _db.batch(
      (batch) => batch.insertAllOnConflictUpdate(_db.collectionCopiesTable, [
        for (final copy in copies) _toCompanion(entryId, copy),
      ]),
    );
  }

  /// Whether [stored] is exactly [owned], in any order, as it would be read
  /// back: a stored copy keeps no key of the add that made it.
  static bool _holdsExactly(
    List<CollectionCopy> stored,
    List<CollectionCopy> owned,
  ) {
    if (stored.length != owned.length) return false;
    final byId = {for (final copy in stored) copy.id: copy};
    return owned.every(
      (copy) => byId[copy.id] == copy.copyWith(clientRequestId: null),
    );
  }

  /// Deletes the copy [copyId] of [entryId], if it is stored.
  Future<void> delete({required String entryId, required String copyId}) =>
      (_db.delete(
        _db.collectionCopiesTable,
      )..where((t) => t.id.equals(copyId) & t.entryId.equals(entryId))).go();

  /// Deletes the copies of [entryId] added here that [keep] does not name:
  /// the ones whose adds are no longer queued.
  Future<void> deleteLocalExcept(String entryId, Set<String> keep) =>
      (_db.delete(_db.collectionCopiesTable)..where(
            (t) =>
                t.entryId.equals(entryId) &
                t.isLocalOnly.equals(true) &
                t.id.isNotIn(keep),
          ))
          .go();

  /// Takes the mark off every copy of [entryId] being removed that [keep]
  /// does not name, so it is owned again.
  Future<void> unmarkAllExcept(String entryId, Set<String> keep) =>
      (_db.update(_db.collectionCopiesTable)..where(
            (t) =>
                t.entryId.equals(entryId) &
                t.removedAt.isNotNull() &
                t.id.isNotIn(keep),
          ))
          .write(const CollectionCopiesTableCompanion(removedAt: Value(null)));

  /// Takes the mark off [copyId], so it is owned again.
  Future<void> unmark(String copyId) =>
      (_db.update(_db.collectionCopiesTable)..where((t) => t.id.equals(copyId)))
          .write(const CollectionCopiesTableCompanion(removedAt: Value(null)));

  /// Writes the values of [copy] over the copy stored under its id for
  /// [entryId], if there is one: what its owner says of it, and its edition.
  /// Not its mark, whether it has been sent, or when it was recorded. Returns
  /// whether there was one.
  Future<bool> writeValues(String entryId, CollectionCopy copy) async {
    final written =
        await (_db.update(_db.collectionCopiesTable)..where(
              (t) => t.id.equals(copy.id) & t.entryId.equals(entryId),
            ))
            .write(_valuesOf(copy));
    return written > 0;
  }

  /// Marks [copyId] as being removed, at [at].
  Future<void> markRemoved(String copyId, {required DateTime at}) =>
      (_db.update(_db.collectionCopiesTable)..where((t) => t.id.equals(copyId)))
          .write(CollectionCopiesTableCompanion(removedAt: Value(at)));

  /// Puts the copies of the entry [from] under the entry [to], for an entry
  /// that moved to a new id (#693).
  ///
  /// Both rows must be there. Run before [from] is deleted, or SQLite deletes
  /// its copies with it. [from] must not be a live entry of [to]'s triplet by
  /// then, since the unique index lets no two live entries share one.
  Future<void> moveToEntry({required String from, required String to}) =>
      (_db.update(_db.collectionCopiesTable)
            ..where((t) => t.entryId.equals(from)))
          .write(CollectionCopiesTableCompanion(entryId: Value(to)));

  /// Watches the owned copies of [userId]'s live entry [entryId], oldest first
  /// and then by id, an undated one last.
  ///
  /// One query, so a move of the entry (`collection_moves`) is followed within
  /// it: a watch on an id the entry has left reads the copies where it went,
  /// and never sees the moment between. `UNION` drops an id already followed,
  /// which ends moves that lead back to each other.
  ///
  /// The date is compared through `JULIANDAY` because timestamps are stored as
  /// ISO-8601 text, which misorders two within one millisecond (#441); those
  /// tie, and the id decides.
  ///
  /// Emits on every write to the tables it reads, equal or not.
  Stream<List<CollectionCopy>> watchOwned({
    required String userId,
    required String entryId,
  }) {
    final copies = _db.collectionCopiesTable;
    return _db
        .customSelect(
          'WITH RECURSIVE followed (id) AS (VALUES (?1) UNION '
          'SELECT m.server_id FROM collection_moves m '
          'JOIN followed f ON f.id = m.local_id) '
          'SELECT c.* FROM collection_copies c '
          'JOIN game_collections g ON g.id = c.entry_id '
          'WHERE c.entry_id IN (SELECT id FROM followed) '
          'AND g.user_id = ?2 AND g.deleted_at IS NULL '
          'AND c.removed_at IS NULL '
          'ORDER BY JULIANDAY(c.created_at) NULLS LAST, c.id',
          variables: [
            Variable.withString(entryId),
            Variable.withString(userId),
          ],
          readsFrom: {
            copies,
            _db.gameCollectionsTable,
            _db.collectionMovesTable,
          },
        )
        .watch()
        .map((rows) => [for (final row in rows) fromRow(copies.map(row.data))]);
  }

  /// The currency of the newest owned copy of [userId]'s live entries that has
  /// money, its price paid before its current value, or null when none has.
  ///
  /// Newest is by date and then by id, an undated copy last. The date is
  /// compared as [watchOwned] compares it.
  ///
  /// An amount with no currency, or a currency with no amount, is no money, as
  /// in [fromRow].
  Future<String?> newestCurrency({required String userId}) async {
    final row = await _db
        .customSelect(
          'SELECT CASE WHEN c.price_paid_amount IS NOT NULL '
          'AND c.price_paid_currency IS NOT NULL '
          'THEN c.price_paid_currency '
          'ELSE c.current_value_currency END AS currency '
          'FROM collection_copies c '
          'JOIN game_collections g ON g.id = c.entry_id '
          'WHERE g.user_id = ?1 AND g.deleted_at IS NULL '
          'AND c.removed_at IS NULL '
          'AND ((c.price_paid_amount IS NOT NULL '
          'AND c.price_paid_currency IS NOT NULL) '
          'OR (c.current_value_amount IS NOT NULL '
          'AND c.current_value_currency IS NOT NULL)) '
          'ORDER BY JULIANDAY(c.created_at) DESC NULLS LAST, c.id DESC '
          'LIMIT 1',
          variables: [Variable.withString(userId)],
          readsFrom: {_db.collectionCopiesTable, _db.gameCollectionsTable},
        )
        .getSingleOrNull();
    return row?.read<String>('currency');
  }

  /// The copy a stored row holds. A condition or date this build can't read,
  /// and an amount with no currency, read as none. It holds no
  /// [CollectionCopy.clientRequestId]: the table has no column for one.
  static CollectionCopy fromRow(CollectionCopiesTableData row) {
    final acquiredOn = row.acquiredOn;
    return CollectionCopy(
      id: row.id,
      release: switch (row.releaseId) {
        null => null,
        final id => CopyRelease(
          id: id,
          editionName: row.editionName,
          releaseYear: row.releaseYear,
        ),
      },
      condition: GameCondition.fromWireOrNull(row.condition),
      acquiredOn: acquiredOn == null ? null : PartialDate.tryParse(acquiredOn),
      acquiredFrom: row.acquiredFrom,
      pricePaid: _moneyOrNull(row.pricePaidAmount, row.pricePaidCurrency),
      currentValue: _moneyOrNull(
        row.currentValueAmount,
        row.currentValueCurrency,
      ),
      note: row.note,
      removedAt: row.removedAt,
      createdAt: row.createdAt,
      isLocalOnly: row.isLocalOnly,
    );
  }

  static Money? _moneyOrNull(int? amount, String? currency) =>
      amount == null || currency == null
      ? null
      : Money(amount: amount, currency: currency);

  /// Sets every column, so an upsert over a stored copy leaves nothing of it.
  static CollectionCopiesTableCompanion _toCompanion(
    String entryId,
    CollectionCopy copy,
  ) => _valuesOf(copy).copyWith(
    id: Value(copy.id),
    entryId: Value(entryId),
    removedAt: Value(copy.removedAt),
    isLocalOnly: Value(copy.isLocalOnly),
    createdAt: Value(copy.createdAt),
  );

  /// The columns an edit of [copy] can change, all of them.
  ///
  /// `GameCollectionRepositoryImpl._withValuesOf` lists the same values for
  /// the recorded copy of the server's entry (#548): a value added here goes
  /// there too.
  static CollectionCopiesTableCompanion _valuesOf(CollectionCopy copy) =>
      CollectionCopiesTableCompanion(
        releaseId: Value(copy.release?.id),
        editionName: Value(copy.release?.editionName),
        releaseYear: Value(copy.release?.releaseYear),
        condition: Value(copy.condition?.toWire()),
        acquiredOn: Value(copy.acquiredOn?.toWire()),
        acquiredFrom: Value(copy.acquiredFrom),
        pricePaidAmount: Value(copy.pricePaid?.amount),
        pricePaidCurrency: Value(copy.pricePaid?.currency),
        currentValueAmount: Value(copy.currentValue?.amount),
        currentValueCurrency: Value(copy.currentValue?.currency),
        note: Value(copy.note),
      );
}
