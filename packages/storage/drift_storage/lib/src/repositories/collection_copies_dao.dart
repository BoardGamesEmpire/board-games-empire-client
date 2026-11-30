import 'package:drift/drift.dart';
import 'package:drift_storage/src/databases/server_database.dart';
import 'package:models/domain.dart';

/// The statements over `collection_copies`, and the mapping between its rows
/// and [CollectionCopy] (#1134).
///
/// For `GameCollectionRepositoryImpl`, which decides what each means for the
/// entry. Nothing here moves an entry's quantity, opens a transaction or checks
/// whose entry a copy is of: a caller has found the entry, for its user, in the
/// transaction it calls these in. [watchOwned] is the exception and filters by
/// the user itself.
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

  /// Adds the copy [draft] describes to [entryId], as one the server has yet
  /// to see. [copyId] is the id its op is queued under.
  Future<void> insertLocal({
    required String entryId,
    required String copyId,
    required DateTime createdAt,
    CopyDraft draft = CopyDraft.empty,
  }) => _db
      .into(_db.collectionCopiesTable)
      .insert(
        _toCompanion(
          entryId,
          CollectionCopy(
            id: copyId,
            condition: draft.condition,
            acquiredOn: draft.acquiredOn,
            acquiredFrom: draft.acquiredFrom,
            pricePaid: draft.pricePaid,
            currentValue: draft.currentValue,
            note: draft.note,
            createdAt: createdAt,
            isLocalOnly: true,
          ),
        ),
      );

  /// Puts [copies] in place of every copy stored for [entryId], one being
  /// removed included. Only the owned ones are stored: the table holds no
  /// other. A copy stored under another entry moves to this one.
  Future<void> replaceAll(String entryId, List<CollectionCopy> copies) async {
    await (_db.delete(
      _db.collectionCopiesTable,
    )..where((t) => t.entryId.equals(entryId))).go();
    final owned = [
      for (final copy in copies)
        if (copy.isOwned) _toCompanion(entryId, copy),
    ];
    if (owned.isEmpty) return;
    await _db.batch(
      (batch) =>
          batch.insertAllOnConflictUpdate(_db.collectionCopiesTable, owned),
    );
  }

  /// Marks [copyId] as being removed, at [at].
  Future<void> markRemoved(String copyId, {required DateTime at}) =>
      (_db.update(_db.collectionCopiesTable)..where((t) => t.id.equals(copyId)))
          .write(CollectionCopiesTableCompanion(removedAt: Value(at)));

  /// Marks every copy of [entryId] as being removed, at [at]. One already
  /// marked keeps its own mark.
  Future<void> markAllRemoved(String entryId, {required DateTime at}) =>
      (_db.update(_db.collectionCopiesTable)
            ..where((t) => t.entryId.equals(entryId) & t.removedAt.isNull()))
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

  /// The copy a stored row holds. A condition or date this build can't read,
  /// and an amount with no currency, read as none.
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
  ) => CollectionCopiesTableCompanion.insert(
    id: copy.id,
    entryId: entryId,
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
    removedAt: Value(copy.removedAt),
    isLocalOnly: Value(copy.isLocalOnly),
    createdAt: Value(copy.createdAt),
  );
}
