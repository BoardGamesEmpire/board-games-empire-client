import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/user/person_name.dart';

part 'game_pool_game.freezed.dart';

/// One collection entry that puts a game in a household's game pool, and the
/// member it belongs to (#492).
///
/// A member who owns a game on two platforms is two owners, one per entry.
/// [username], [displayName] and [avatarUrl] come from the member's `user`
/// projection, as a household member's do.
@freezed
abstract class GamePoolOwner with _$GamePoolOwner {
  const factory GamePoolOwner({
    /// The household member's id.
    required String memberId,

    /// The member's user id.
    required String userId,

    /// The collection entry that shares the game.
    required String collectionEntryId,

    /// The platform the entry is on.
    required String platformId,
    required String platformName,

    /// The member's account name, display name and avatar. [displayName] and
    /// [avatarUrl] are null for an account that has not set them.
    String? username,
    String? displayName,
    String? avatarUrl,
  }) = _GamePoolOwner;
  const GamePoolOwner._();

  /// The name to show for this owner, by the rule a member's is shown by:
  /// [displayName], else [username]. Null where neither is present.
  String? get name => personName(displayName: displayName, username: username);
}

/// One game in a household's game pool, with the owners the viewer can see
/// (#492).
///
/// The server sends one row per game, so a game several members own is one
/// [GamePoolGame] that names each of them. [owners] stay in the server's
/// order: shown name, then member, then entry.
@freezed
abstract class GamePoolGame with _$GamePoolGame {
  const factory GamePoolGame({
    required String gameId,
    required String title,
    required List<GamePoolOwner> owners,
    String? thumbnail,
  }) = _GamePoolGame;
}
