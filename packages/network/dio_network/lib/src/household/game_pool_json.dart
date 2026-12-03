import 'package:dio_network/src/network/json_reads.dart';
import 'package:dio_network/src/network/user_projection.dart';
import 'package:models/domain.dart';

/// Maps one row of `GET /households/:id/games` to a [GamePoolGame] (#492).
///
/// A row is the server's game summary, `id`, `title` and `thumbnail`, and its
/// `owners`: one per collection entry that puts the game in the game pool,
/// kept in the order the server sent them. The summary's description is not
/// read, because nothing shows it. An empty thumbnail is none, as the column
/// can hold one.
///
/// `owners` is read strictly. A missing list would read as a game nobody
/// shares, and the server has no row for such a game.
GamePoolGame mapGamePoolGame(Map<String, dynamic> json) {
  final owners = json['owners'];
  if (owners is! List) {
    throw FormatException(
      'game pool "owners" is ${owners.runtimeType}, expected a list',
    );
  }
  final thumbnail = json['thumbnail'];
  return GamePoolGame(
    gameId: json['id'] as String,
    title: json['title'] as String,
    thumbnail: thumbnail is String && thumbnail.isNotEmpty ? thumbnail : null,
    owners: [
      for (final owner in owners)
        _mapGamePoolOwner(requireObject(owner, 'game pool owner')),
    ],
  );
}

/// Maps one owner: the member, the entry and its platform, and the member's
/// `user` as the household list embeds it.
GamePoolOwner _mapGamePoolOwner(Map<String, dynamic> json) {
  // The server always names the owner's account, so a missing one is a
  // contract breach here, not a nameless member as on the roster.
  final user = requireObject(json['user'], 'game pool owner user');
  final platform = requireObject(json['platform'], 'game pool owner platform');
  final projection = readUserProjection(user, row: 'game pool owner');
  return GamePoolOwner(
    memberId: json['memberId'] as String,
    userId: user['id'] as String,
    collectionEntryId: json['collectionEntryId'] as String,
    platformId: platform['id'] as String,
    platformName: platform['name'] as String,
    username: projection.username,
    displayName: projection.displayName,
    avatarUrl: projection.avatarUrl,
  );
}
