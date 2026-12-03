import 'package:freezed_annotation/freezed_annotation.dart';

part 'excluded_game.freezed.dart';

/// Where one of the member's excluded games stands against the server (#493).
enum ExcludedGameState {
  /// The server has it as an excluded game.
  excluded,

  /// The member excluded it on this device and the server has yet to hear.
  waitingToExclude,

  /// The member put it back on this device and the server has yet to hear.
  /// It is kept, so a refresh before the server hears doesn't bring the game
  /// back, but no list shows it: to the member it is put back at once.
  waitingToRestore,
}

/// One of the viewer's own collection entries, held back from one household's
/// game pool (#493).
///
/// The server sends [collectionEntryId], [excludedAt], the platform game and
/// its game summary, and the [reason]. [householdId] is the household the
/// list was read for. [platformName] is null where the platform is not known:
/// the server does not send it, so only a local read can fill it in.
///
/// The [reason] is the member's own note. [toString] names none of it, so it
/// cannot reach a log or a crash report through a printed object.
@freezed
abstract class ExcludedGame with _$ExcludedGame {
  const factory ExcludedGame({
    required String householdId,
    required String collectionEntryId,
    required String gameId,
    required String title,
    required String platformGameId,
    String? thumbnail,
    String? platformName,
    String? reason,

    /// When the server first excluded it. Null for one that has yet to reach
    /// it.
    DateTime? excludedAt,
    @Default(ExcludedGameState.excluded) ExcludedGameState state,
  }) = _ExcludedGame;
  const ExcludedGame._();

  @override
  String toString() =>
      'ExcludedGame(householdId: $householdId, '
      'collectionEntryId: $collectionEntryId, state: ${state.name})';
}
