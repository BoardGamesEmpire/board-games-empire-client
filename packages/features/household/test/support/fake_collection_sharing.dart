import 'dart:async';

import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// The viewer's member rows, in memory (#493): each watch replays the
/// household's roster, then hears each change, as the drift cache's does.
///
/// Only [watchMembers] is faked: it is all the "Your sharing" section reads.
class FakeMemberStore implements HouseholdRepository {
  final _rosters = <String, List<HouseholdMember>>{};
  final _watchers =
      <({String householdId, StreamController<List<HouseholdMember>> out})>[];

  /// Sets [householdId]'s roster and tells its watchers.
  void setRoster(String householdId, List<HouseholdMember> members) {
    _rosters[householdId] = List.unmodifiable(members);
    for (final watcher in [..._watchers]) {
      if (watcher.householdId == householdId) {
        watcher.out.add(_rosters[householdId]!);
      }
    }
  }

  /// Writes [on] onto [userId]'s row in [householdId], [waiting] or not, as
  /// a sharing change and its settle do.
  void setSharing(
    String householdId,
    String userId, {
    required bool on,
    required bool waiting,
  }) => setRoster(householdId, [
    for (final member in _rosters[householdId] ?? const <HouseholdMember>[])
      if (member.userId == userId)
        member.copyWith(
          collectionSharing: on,
          collectionSharingWaiting: waiting,
        )
      else
        member,
  ]);

  @override
  Stream<List<HouseholdMember>> watchMembers(String householdId) {
    late final StreamController<List<HouseholdMember>> out;
    late final ({
      String householdId,
      StreamController<List<HouseholdMember>> out,
    })
    watcher;
    out = StreamController<List<HouseholdMember>>(
      onListen: () {
        out.add(_rosters[householdId] ?? const []);
        watcher = (householdId: householdId, out: out);
        _watchers.add(watcher);
      },
      onCancel: () => _watchers.remove(watcher),
    );
    return out.stream;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// Records each op a write sends at once (#493), as `{queue id}`, in the
/// order sent, and answers each with [answer]. While [claimError] is set,
/// each claim throws it instead, as a queue disposed with its session does.
/// While [holdSends] is set, each send waits for the completer it adds to
/// [held].
class FakeSyncOperationSender implements SyncOperationSender {
  /// The queue ids of every send tried, in order, those whose claim threw
  /// included.
  final attempted = <String>[];

  /// The queue ids sent, in order.
  final sent = <String>[];

  /// The ops sent, in order.
  final ops = <SyncOperation>[];

  /// What each send comes to.
  SyncDelivery answer = const SyncDelivered();

  /// What each claim throws while set.
  Error? claimError;

  bool holdSends = false;
  final held = <Completer<void>>[];

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) async {
    if (holdSends) {
      final hold = Completer<void>();
      held.add(hold);
      await hold.future;
    }
    attempted.add(entryId);
    final error = claimError;
    if (error != null) throw error;
    sent.add(entryId);
    ops.add(operation);
    return answer;
  }

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) =>
      throw UnimplementedError("deliverEntry is the drain's");
}

/// The viewer's collection sharing and excluded games, in memory (#493).
///
/// Each write lands at once, as the drift repository's does: a sharing
/// change on [members] as waiting, and an exclusion as a waiting row on top
/// of the list. Every write is recorded in [writes], in order, the reason
/// included, since only a test reads it. While [writeError] is set every
/// write throws it and changes nothing.
class FakeCollectionSharingRepository implements CollectionSharingRepository {
  FakeCollectionSharingRepository({this.members, this.userId = 'u-me'});

  /// Where a sharing change lands, or null to land nowhere.
  final FakeMemberStore? members;

  /// The viewer, whose member row a sharing change writes.
  final String userId;

  /// Every write, as a line: `sharing {household} on|off`,
  /// `exclude {household} {entry},{entry}`,
  /// `reason {household} {entry} {reason or null}`,
  /// `restore {household} {entry}`.
  final writes = <String>[];

  /// What every write throws while set.
  Error? writeError;

  /// Holds each write until the completer it adds here completes, while
  /// set.
  bool holdWrites = false;
  final held = <Completer<void>>[];

  final _stored = <String, List<ExcludedGame>?>{};

  /// The games put back whose restore is still to settle, by household and
  /// entry: hidden, as the drift repository keeps them waiting to be put
  /// back, and left out of a list read meanwhile.
  final _restoring = <(String, String)>{};
  final _watchers =
      <({String householdId, StreamController<List<ExcludedGame>?> out})>[];
  var _ops = 0;

  /// Sets [householdId]'s stored list, null for none, and tells its
  /// watchers.
  void store(String householdId, List<ExcludedGame>? games) {
    _stored[householdId] = games == null ? null : List.unmodifiable(games);
    for (final watcher in [..._watchers]) {
      if (watcher.householdId == householdId) {
        watcher.out.add(_stored[householdId]);
      }
    }
  }

  /// Fails every watch of [householdId].
  void fail(String householdId, Object error) {
    for (final watcher in [..._watchers]) {
      if (watcher.householdId == householdId) watcher.out.addError(error);
    }
  }

  /// [householdId]'s stored list.
  List<ExcludedGame>? storedFor(String householdId) => _stored[householdId];

  Future<void> _land(String line) async {
    await _ready();
    writes.add(line);
  }

  /// Waits out [holdWrites], then throws [writeError] if it is set.
  Future<void> _ready() async {
    if (holdWrites) {
      final hold = Completer<void>();
      held.add(hold);
      await hold.future;
    }
    final error = writeError;
    if (error != null) throw error;
  }

  QueuedSharingOp _queued(CollectionSharingOperation operation) =>
      (syncQueueId: 'q-${++_ops}', operation: operation);

  /// Waiting rows first, each group in the order it is in.
  static List<ExcludedGame> _ordered(Iterable<ExcludedGame> games) => [
    for (final game in games)
      if (game.state == ExcludedGameState.waitingToExclude) game,
    for (final game in games)
      if (game.state != ExcludedGameState.waitingToExclude) game,
  ];

  @override
  Future<QueuedSharingOp> setCollectionSharing(
    String householdId, {
    required bool on,
  }) async {
    await _land('sharing $householdId ${on ? 'on' : 'off'}');
    members?.setSharing(householdId, userId, on: on, waiting: true);
    return _queued(
      SetCollectionSharingOperation(
        householdId: householdId,
        collectionSharing: on,
      ),
    );
  }

  @override
  Future<List<QueuedSharingOp>> excludeGames(
    String householdId,
    List<GameCollectionListItem> picked,
  ) async {
    await _land(
      'exclude $householdId ${picked.map((p) => p.entry.id).join(',')}',
    );
    final listed = _stored[householdId] ?? const <ExcludedGame>[];
    final ids = {for (final game in listed) game.collectionEntryId};
    final added = <ExcludedGame>[
      for (final item in picked)
        if (ids.add(item.entry.id))
          ExcludedGame(
            householdId: householdId,
            collectionEntryId: item.entry.id,
            gameId: item.gameId,
            title: item.title,
            platformGameId: item.entry.platformGameId,
            thumbnail: item.thumbnail,
            platformName: item.platformName,
            state: ExcludedGameState.waitingToExclude,
          ),
    ];
    for (final game in added) {
      _restoring.remove((householdId, game.collectionEntryId));
    }
    store(householdId, _ordered([...added.reversed, ...listed]));
    return [
      for (final game in added)
        _queued(
          ExcludeGameOperation(
            householdId: householdId,
            collectionEntryId: game.collectionEntryId,
          ),
        ),
    ];
  }

  @override
  Future<QueuedSharingOp> setExclusionReason(
    String householdId,
    String collectionEntryId,
    String? reason,
  ) async {
    final trimmed = reason?.trim();
    final kept = trimmed == null || trimmed.isEmpty ? null : trimmed;
    await _ready();
    final listed = _stored[householdId] ?? const <ExcludedGame>[];
    if (!listed.any((game) => game.collectionEntryId == collectionEntryId)) {
      // Refused, so not a write.
      throw StateError('no such excluded game');
    }
    writes.add('reason $householdId $collectionEntryId $kept');
    store(
      householdId,
      _ordered([
        for (final game in listed)
          if (game.collectionEntryId == collectionEntryId)
            game.copyWith(
              reason: kept,
              state: ExcludedGameState.waitingToExclude,
            )
          else
            game,
      ]),
    );
    return _queued(
      ExcludeGameOperation(
        householdId: householdId,
        collectionEntryId: collectionEntryId,
        sendsReason: true,
        reason: kept,
      ),
    );
  }

  @override
  Future<QueuedSharingOp> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  ) async {
    await _land('restore $householdId $collectionEntryId');
    _restoring.add((householdId, collectionEntryId));
    store(householdId, [
      for (final game in _stored[householdId] ?? const <ExcludedGame>[])
        if (game.collectionEntryId != collectionEntryId) game,
    ]);
    return _queued(
      RestoreExcludedGameOperation(
        householdId: householdId,
        collectionEntryId: collectionEntryId,
      ),
    );
  }

  @override
  Stream<List<ExcludedGame>?> watchExcludedGames(String householdId) {
    late final StreamController<List<ExcludedGame>?> out;
    late final ({
      String householdId,
      StreamController<List<ExcludedGame>?> out,
    })
    watcher;
    out = StreamController<List<ExcludedGame>?>(
      onListen: () {
        out.add(_stored[householdId]);
        watcher = (householdId: householdId, out: out);
        _watchers.add(watcher);
      },
      onCancel: () => _watchers.remove(watcher),
    );
    return out.stream;
  }

  @override
  Future<int> excludedGamesMark() async => 0;

  /// Stores [fresh], keeping the rows still waiting, as the drift repository
  /// does: one waiting to be excluded as it is, and one waiting to be put
  /// back left out.
  @override
  Future<void> cacheExcludedGames(
    String householdId,
    List<ExcludedGame> fresh, {
    required int settledSince,
  }) async {
    final waiting = [
      for (final game in _stored[householdId] ?? const <ExcludedGame>[])
        if (game.state == ExcludedGameState.waitingToExclude) game,
    ];
    final ids = {for (final game in waiting) game.collectionEntryId};
    store(householdId, [
      ...waiting,
      for (final game in fresh)
        if (!ids.contains(game.collectionEntryId) &&
            !_restoring.contains((householdId, game.collectionEntryId)))
          game,
    ]);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// Answers each excluded games read with [games], or with [error] while it
/// is set, or holds it until a completer from [holdNext] completes. Counts
/// the reads.
class FakeSharingRemote implements CollectionSharingRemoteDataSource {
  FakeSharingRemote({this.games = const []});

  List<ExcludedGame> games;
  Object? error;
  final reads = <String>[];
  final _held = <Completer<List<ExcludedGame>>>[];

  Completer<List<ExcludedGame>> holdNext() {
    final held = Completer<List<ExcludedGame>>();
    _held.add(held);
    return held;
  }

  @override
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId) {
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

/// The viewer's collection as list rows, fed by the test: [items] adds a
/// list, as the repository's watch emits one, and [fail] and [end] stop it.
class FakeCollection implements GameCollectionRepository {
  final _items = StreamController<List<GameCollectionListItem>>.broadcast();
  List<GameCollectionListItem>? _last;

  void items(List<GameCollectionListItem> items) =>
      _items.add(_last = List.unmodifiable(items));

  void fail() => _items.addError(StateError('the collection failed'));

  Future<void> end() => _items.close();

  /// The last list, then each one after it. Subscribed to [_items] as it
  /// delivers the last, so a list given while a listener is paused waits
  /// behind it rather than being lost.
  @override
  Stream<List<GameCollectionListItem>> watchCollectionListItems() {
    late final StreamController<List<GameCollectionListItem>> out;
    StreamSubscription<List<GameCollectionListItem>>? live;
    out = StreamController<List<GameCollectionListItem>>(
      onListen: () {
        final last = _last;
        if (last != null) out.add(last);
        live = _items.stream.listen(
          out.add,
          onError: out.addError,
          onDone: () {
            // Ended, so there is nothing to cancel: the end reaches the
            // listener without waiting on a cancel.
            live = null;
            unawaited(out.close());
          },
        );
      },
      onCancel: () => live?.cancel(),
    );
    return out.stream;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

final _at = DateTime.utc(2026);

/// The viewer's member row in [householdId], sharing [on] or not.
HouseholdMember sharingMember(
  String householdId, {
  String userId = 'u-me',
  bool on = true,
  bool waiting = false,
  HouseholdRole role = HouseholdRole.householdMember,
}) => HouseholdMember(
  id: 'm-$userId',
  userId: userId,
  householdId: householdId,
  role: role,
  collectionSharing: on,
  collectionSharingWaiting: waiting,
  createdAt: _at,
  updatedAt: _at,
);

/// An excluded game of entry [id] in [householdId], titled [title].
ExcludedGame excludedGame(
  String householdId,
  String id,
  String title, {
  String? platform,
  String? reason,
  DateTime? excludedAt,
  ExcludedGameState state = ExcludedGameState.excluded,
}) => ExcludedGame(
  householdId: householdId,
  collectionEntryId: id,
  gameId: 'g-$id',
  title: title,
  platformGameId: 'pg-$id',
  platformName: platform,
  reason: reason,
  excludedAt: excludedAt,
  state: state,
);

/// A collection entry [id], titled [title], on [platform].
GameCollectionListItem collectionItem(
  String id,
  String title, {
  String platform = 'Tabletop',
  PlatformType type = PlatformType.tabletop,
  GameMedium medium = GameMedium.physical,
  bool localOnly = false,
  String? subtitle,
}) => GameCollectionListItem(
  entry: GameCollection(
    id: id,
    userId: 'u-me',
    platformGameId: 'pg-$id',
    medium: medium,
    createdAt: _at,
    updatedAt: _at,
    isLocalOnly: localOnly,
  ),
  gameId: 'g-$id',
  title: title,
  subtitle: subtitle,
  platformName: platform,
  platformType: type,
);
