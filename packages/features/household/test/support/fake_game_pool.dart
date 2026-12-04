import 'dart:async';

import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// A game pool cache held in memory (#492): what a household holds is null
/// until [store] or a sync's write sets it, and every watcher hears each
/// change, as the drift cache's watch does.
class FakeGamePoolRepository implements HouseholdGamePoolRepository {
  final _stored = <String, List<GamePoolGame>?>{};
  final _watchers =
      <({String householdId, StreamController<List<GamePoolGame>?> out})>[];

  /// Sets [householdId]'s stored game pool, null for none, and tells its
  /// watchers.
  void store(String householdId, List<GamePoolGame>? games) {
    _stored[householdId] = games;
    for (final watcher in [..._watchers]) {
      if (watcher.householdId == householdId) watcher.out.add(games);
    }
  }

  /// Fails every watch of [householdId], as a read the cache can't answer.
  void fail(String householdId, Object error) {
    for (final watcher in [..._watchers]) {
      if (watcher.householdId == householdId) watcher.out.addError(error);
    }
  }

  /// Ends every watch, as the session's end closes them.
  Future<void> end() async {
    final watchers = [..._watchers];
    _watchers.clear();
    for (final watcher in watchers) {
      unawaited(watcher.out.close());
    }
  }

  @override
  Future<void> replaceGamePool(
    String householdId,
    List<GamePoolGame> games,
  ) async => store(householdId, List.unmodifiable(games));

  @override
  Future<void> clearGamePool(String householdId) async =>
      store(householdId, null);

  @override
  Stream<List<GamePoolGame>?> watchGamePool(String householdId) {
    late final StreamController<List<GamePoolGame>?> out;
    late final ({
      String householdId,
      StreamController<List<GamePoolGame>?> out,
    })
    watcher;
    out = StreamController<List<GamePoolGame>?>(
      onListen: () {
        out.add(_stored[householdId]);
        watcher = (householdId: householdId, out: out);
        _watchers.add(watcher);
      },
      onCancel: () => _watchers.remove(watcher),
    );
    return out.stream;
  }
}

/// Answers each game pool read with [games], or with [error] while it is
/// set, or holds it until a completer from [holdNext] completes. Counts the
/// reads.
class FakeGamePoolRemote implements HouseholdRemoteDataSource {
  FakeGamePoolRemote({this.games = const []});

  /// What a read answers.
  List<GamePoolGame> games;

  /// What a read fails with, while set.
  Object? error;

  /// Every household read, in order.
  final reads = <String>[];

  final _held = <Completer<List<GamePoolGame>>>[];

  /// Holds the next read until the returned completer completes.
  Completer<List<GamePoolGame>> holdNext() {
    final held = Completer<List<GamePoolGame>>();
    _held.add(held);
    return held;
  }

  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) {
    reads.add(householdId);
    if (_held.isNotEmpty) return _held.removeAt(0).future;
    final error = this.error;
    if (error != null) return Future.error(error);
    return Future.value(games);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// One owner of a game in a game pool: member `m-<member>`, user
/// `u-<member>` unless [userId] says otherwise, on [platform].
GamePoolOwner gamePoolOwner(
  String member,
  String platform, {
  String? name,
  String? userId,
}) => GamePoolOwner(
  memberId: 'm-$member',
  userId: userId ?? 'u-$member',
  collectionEntryId: 'e-$member-$platform',
  platformId: 'p-${platform.toLowerCase()}',
  platformName: platform,
  displayName: name,
);
