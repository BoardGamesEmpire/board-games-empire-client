import 'package:drift/drift.dart';

class HouseholdsTable extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get description => text().nullable()();
  TextColumn get image => text().nullable()();

  /// The household's member invite policy, by its wire name (#476). Null
  /// until a server read carrying the household's settings writes it.
  TextColumn get memberInvitePolicy => text().nullable()();

  /// Who can see the household, by the reach's wire name (#123). Null until a
  /// server read writes it, and for a reach this client could not read: both
  /// read as unknown.
  TextColumn get reach => text().nullable()();

  /// Who can see the household's game pool, by the reach's wire name (#123).
  /// One of the household's settings, so it is written only with them, as
  /// [memberInvitePolicy] is. Null reads as unknown.
  TextColumn get gamePoolReach => text().nullable()();

  /// The server's id for the household's language tag (#123). Every server
  /// answer carries it. Null when the household has no language.
  TextColumn get languageTagId => text().nullable()();

  /// The language tag's canonical BCP 47 tag, such as `pt-BR` (#123). Null
  /// when the household has no language, or when no answer naming
  /// [languageTagId] has carried the tag yet.
  TextColumn get languageTag => text().nullable()();

  /// The language tag's display name, such as `Portuguese (Brazil)` (#123).
  /// Held and cleared with [languageTag].
  TextColumn get languageName => text().nullable()();

  /// True when this row has local changes not yet synced to the server.
  BoolColumn get isDirty => boolean().withDefault(const Constant(false))();

  /// True when this row was created offline / optimistically and has not
  /// yet been confirmed by the server. Set on the optimistic create row
  /// (#39) and cleared on reconcile once the server assigns the id.
  BoolColumn get isLocalOnly => boolean().withDefault(const Constant(false))();

  DateTimeColumn get deletedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  String get tableName => 'households';
}
