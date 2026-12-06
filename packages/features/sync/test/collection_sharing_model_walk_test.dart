import 'dart:math';

import 'package:di/di.dart' show LocalClockService;
import 'package:drift_storage/drift_storage.dart';
import 'package:drift_storage/drift_storage_native.dart'
    show inMemoryServerDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:sync_queue/sync_queue.dart';

import 'support/fake_remotes.dart';
import 'support/harness.dart' show kUserId, serverHousehold;

/// Another user signed in to the same server on this device, whose cached
/// state the walk must never touch (#493).
const _kOtherUserId = 'user-other';
const _kHouseholds = ['hh-1', 'hh-2'];
const _kPlatformGames = ['pg-1', 'pg-2', 'pg-3', 'pg-4', 'pg-5'];

/// What every reason the walk gives holds, so a log line or a stored error
/// that holds one is found.
const _kNote = 'note-';

/// The reasons the walk gives: two short ones, a blank one, none, and one
/// over the most the server takes, which the remote refuses to send.
final _kReasons = <String?>[
  '${_kNote}alpha',
  '  ${_kNote}beta  ',
  '   ',
  null,
  '${_kNote}long ' * 101,
];

/// The states of an excluded game whose ops are still queued.
const _waiting = <ExcludedGameState>[
  ExcludedGameState.waitingToExclude,
  ExcludedGameState.waitingToRestore,
];

/// The stamp the server gave both members of each household before the walk.
final _kSeededAt = DateTime.utc(2026, 10, 2);

/// A random walk of collection sharing changes and excluded games through
/// the real sender, drain and stuck ops recovery, over real drift storage,
/// against a small model server of memberships, collection entries and
/// exclusions (#493).
///
/// The moves: turn collection sharing on or off; exclude an entry, synced or
/// local-only, from a household's game pool; set or clear its reason; put it
/// back; add or remove an entry; the user leaves a household on another
/// device; a drain pass, or a send right after a write, on a connection that
/// loses answers, drops requests, meets a busy server or a refusal, which
/// parks the op; a retry or a discard of a stuck op, the refresh after a
/// discard failing some of the time, as offline; a roster read or an
/// excluded games read, fresh, or started now and landing later, after
/// settles; pruning completed ops; a restart over the same database; and a
/// device clock that moves on every step and sometimes by hours.
///
/// The oracle is the walk's own record of what each move and each answer did,
/// kept by the rules the repositories document. After every step it checks,
/// reading the tables directly and never the repositories' queries:
/// - the user's member rows: collection sharing at rest, its stamp, and the
///   change waiting, which is always the last one still outstanding;
/// - the user's excluded games, by household and entry id, with their state,
///   reason and when the server excluded each;
/// - every op still queued, with what it names and sends, its status and
///   count;
/// - which households' game pools the user still keeps, and which the sender
///   asked to read again;
/// - another user's member rows, excluded games, queue and game pools, as
///   they were seeded: never touched;
/// - and that no log line and no stored error holds a reason.
///
/// The server checks each request as it arrives: an op goes out only with no
/// earlier op of its entry, or of its household's collection sharing, still
/// to go, and an exclusion or a restore only under the id the server gave
/// the entry.
///
/// Each walk ends one of two ways. Either everything still queued is sent,
/// stuck ops retried, or the user gives everything up, each op refused and
/// discarded. Either way the store is checked against the record, then read
/// fresh and checked against the server. A walk that sent everything also
/// checks that the server holds what the user last asked for, wherever no op
/// of it the server applied was discarded, and no exclusion that sends no
/// reason landed over a restore that never went out, which leaves the
/// server's reason as it was.
void main() {
  // A failed walk prints its seed and its steps.
  // `--dart-define=WALKS=200` searches further, `--dart-define=FIRST_WALK=17
  // --dart-define=WALKS=1` walks one again, and `--dart-define=STEPS=600`
  // walks longer. The seed picks the ending, odd seeds sending everything
  // and even ones giving it up; `--dart-define=ENDING=` `send` or `discard`
  // sets it for every walk.
  const first = int.fromEnvironment('FIRST_WALK', defaultValue: 1);
  const walks = int.fromEnvironment('WALKS', defaultValue: 8);
  const steps = int.fromEnvironment('STEPS', defaultValue: 300);
  const ending = String.fromEnvironment('ENDING');
  for (var seed = first; seed < first + walks; seed++) {
    final giveUp = ending.isEmpty ? seed.isEven : ending == 'discard';
    test(
      'a random walk of collection sharing ends with this device as the '
      'server has it (seed $seed, '
      '${giveUp ? 'everything given up' : 'everything sent'})',
      () async {
        final walk = await _Walk.open(seed);
        addTearDown(walk.close);
        await walk.run(steps, giveUp: giveUp);
      },
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}

// ── The record ───────────────────────────────────────────────────────────

enum _Kind { add, remove, share, exclude, restore }

/// What the walk knows of the user's entry of one platform game.
class _Entry {
  _Entry(this.id, this.platformGameId);

  /// The id it is stored and queued under: its local id, then the server's.
  String id;
  final String platformGameId;

  /// Whether its add has landed.
  bool landed = false;

  /// Whether its removal is queued, or has landed.
  bool removed = false;

  /// Whether it is gone from this device: its removal landed, or its add
  /// was discarded.
  bool gone = false;

  /// Whether an op of its own was ever stuck or discarded, so what the
  /// server holds of it is no longer what the user last asked.
  bool troubled = false;
}

/// One queued op as the walk expects it.
class _Op {
  _Op(
    this.id,
    this.kind, {
    this.household,
    this.entry,
    this.on,
    this.sendsReason = false,
    this.reason,
  });

  /// Its queue entry's id.
  final String id;
  final _Kind kind;
  final String? household;
  final _Entry? entry;

  /// The collection sharing a sharing change asks for.
  final bool? on;
  final bool sendsReason;
  final String? reason;

  bool completed = false;
  int retryCount = 0;

  /// Whether the server applied an attempt of it whose answer was lost.
  bool reached = false;

  /// Whether its last attempt failed and was counted, or parked it.
  bool failed = false;

  bool get stuck => !completed && retryCount >= SyncQueueEntry.maxRetries;

  bool get ofSharing =>
      kind == _Kind.share || kind == _Kind.exclude || kind == _Kind.restore;

  bool get ofGame => kind == _Kind.exclude || kind == _Kind.restore;

  bool get overLong =>
      (reason?.length ?? 0) > CollectionSharingRemoteDataSource.maxReasonLength;

  /// Whether [other] changes the same thing: the same household's collection
  /// sharing, or the same game in the same household.
  bool sameRecord(_Op other) => switch (kind) {
    _Kind.share => other.kind == _Kind.share && other.household == household,
    _Kind.exclude || _Kind.restore =>
      other.ofGame &&
          other.household == household &&
          identical(other.entry, entry),
    _Kind.add || _Kind.remove => false,
  };

  /// What its ops go out in order within: its household's collection
  /// sharing, or its entry.
  Object get lane => kind == _Kind.share ? 'sharing of $household' : entry!;

  /// What it names and sends, as [_describeQueued] words a queued op.
  String describe() => switch (kind) {
    _Kind.add => 'add ${entry!.id}',
    _Kind.remove => 'remove ${entry!.id}',
    _Kind.share => 'share $household $on',
    _Kind.exclude => _describeExclusion(
      household!,
      entry!.id,
      sendsReason: sendsReason,
      reason: reason,
    ),
    _Kind.restore => 'restore $household ${entry!.id}',
  };

  @override
  String toString() => '$id (${describe()})';
}

String _describeExclusion(
  String householdId,
  String entryId, {
  required bool sendsReason,
  required String? reason,
}) =>
    'exclude $householdId $entryId '
    '${sendsReason ? 'reason ${_shortReason(reason)}' : 'no reason'}';

/// [reason], cut short when long. A long one keeps its length and a hash
/// of the whole, so two that differ past the cut still compare unequal.
String _shortReason(String? reason) => reason == null
    ? 'none'
    : reason.length > 20
    ? '"${reason.substring(0, 12)}…" (${reason.length}, '
          '#${reason.hashCode.toRadixString(16)})'
    : '"$reason"';

String _describeQueued(SyncOperation op) => switch (op) {
  SetCollectionSharingOperation(:final householdId, :final collectionSharing) =>
    'share $householdId $collectionSharing',
  ExcludeGameOperation(
    :final householdId,
    :final collectionEntryId,
    :final sendsReason,
    :final reason,
  ) =>
    _describeExclusion(
      householdId,
      collectionEntryId,
      sendsReason: sendsReason,
      reason: reason,
    ),
  RestoreExcludedGameOperation(:final householdId, :final collectionEntryId) =>
    'restore $householdId $collectionEntryId',
  AddToCollectionOperation() => 'add ${op.collectionEntryId}',
  RemoveFromCollectionOperation() => 'remove ${op.collectionEntryId}',
  _ => 'unexpected ${op.runtimeType}',
};

/// The user's excluded game as the walk expects its row.
class _Row {
  _Row(this.state, this.reason, this.excludedAt);

  ExcludedGameState state;
  String? reason;
  DateTime? excludedAt;

  String describe() => '${state.name}, ${_shortReason(reason)}, $excludedAt';
}

/// The user's member row of one household as the walk expects it.
class _Member {
  _Member(this.stamp);

  /// Whether this device holds it.
  bool present = true;

  /// Collection sharing as the server last said, and when it stamped that.
  bool atRest = true;
  DateTime stamp;

  /// The change waiting to be sent, if any.
  bool? pending;

  String describe() => 'at rest $atRest, stamped $stamp, waiting $pending';
}

/// A household roster read: the memberships the household repository could
/// purge, read first, the households the record held then, and what the
/// server answered.
typedef _RosterRead = ({
  Map<String, String> purgeable,
  Set<String> present,
  List<({String householdId, bool sharing, DateTime stamp})> snapshot,
});

// ── The server ───────────────────────────────────────────────────────────

/// What befalls one request.
enum _Fault {
  /// Answered.
  none,

  /// Never reached the server.
  offline,

  /// Done by the server, and its answer lost.
  lost,

  /// A 503: not done, and counted.
  busy,

  /// A 409: refused, which parks the op.
  refuse,
}

/// What one request came to, as the server saw it.
class _Outcome {
  _Outcome(this.fault, {this.answer, this.gone = false, this.invalid = false});

  final _Fault fault;

  /// The server's answer, when it answered one.
  final Object? answer;

  /// Whether the server said the op can no longer apply.
  final bool gone;

  /// Whether the remote refused to send it at all.
  final bool invalid;
}

class _ServerEntry {
  _ServerEntry(this.platformGameId, this.key);

  final String platformGameId;
  final String key;
  bool deleted = false;
}

/// A small server of the user's memberships, collection entries and
/// exclusions, with the backend's rules for each (#493):
/// - a sharing change to the value held is no change, and keeps its stamp;
/// - an exclusion of a game excluded already succeeds, and replaces the
///   reason only when one is sent; one of an entry that is gone, or removed,
///   is refused as such;
/// - a restore of a game not excluded, or of a removed entry, is refused as
///   not excluded;
/// - the list leaves out the exclusions of removed entries;
/// - leaving a household clears the user's exclusions there.
class _Server {
  _Server(this.onRequest);

  /// Called with each request that reaches the server, before it is done.
  final void Function(String method, String? householdId, String? entryId)
  onRequest;

  final DateTime _base = DateTime.utc(2026, 11);
  int _tick = 0;

  DateTime _stamp() => _base.add(Duration(seconds: ++_tick));

  /// The user's membership of each household, null once they left it.
  final Map<String, ({bool sharing, DateTime stamp})?> memberships = {
    for (final householdId in _kHouseholds)
      householdId: (sharing: true, stamp: _kSeededAt),
  };

  final Map<String, _ServerEntry> entries = {};
  final Map<String, String> _byKey = {};
  final Map<(String, String), ({String? reason, DateTime at})> exclusions = {};

  /// Decides each request's fate.
  _Fault Function() fault = () => _Fault.none;

  /// The queue entry being sent, which each outcome is recorded for.
  String? delivering;
  final List<_Outcome> outcomes = [];

  late final sharingRemote = _SharingRemote(this);
  late final collectionRemote = _CollectionRemote(this);

  void leave(String householdId) {
    memberships[householdId] = null;
    exclusions.removeWhere((key, _) => key.$1 == householdId);
  }

  /// Every household the user is a member of, with their collection sharing
  /// there.
  List<({String householdId, bool sharing, DateTime stamp})> roster() => [
    for (final MapEntry(key: householdId, value: membership)
        in memberships.entries)
      if (membership != null)
        (
          householdId: householdId,
          sharing: membership.sharing,
          stamp: membership.stamp,
        ),
  ];

  /// The user's exclusions in [householdId] the list shows, newest first.
  List<ExcludedGame> excludedGames(String householdId) {
    final listed = [
      for (final MapEntry(key: (household, entryId), value: held)
          in exclusions.entries)
        if (household == householdId && !entries[entryId]!.deleted)
          _gameOf(householdId, entryId, held),
    ]..sort((a, b) => b.excludedAt!.compareTo(a.excludedAt!));
    return listed;
  }

  ExcludedGame _gameOf(
    String householdId,
    String entryId,
    ({String? reason, DateTime at}) held,
  ) {
    final index = _kPlatformGames.indexOf(entries[entryId]!.platformGameId);
    return ExcludedGame(
      householdId: householdId,
      collectionEntryId: entryId,
      gameId: 'g-$index',
      title: 'Game $index',
      platformGameId: entries[entryId]!.platformGameId,
      reason: held.reason,
      excludedAt: held.at,
    );
  }

  /// Starts a request: the server sees it, and its fault is drawn.
  _Fault _begin(String method, String? householdId, String? entryId) {
    onRequest(method, householdId, entryId);
    return fault();
  }

  /// Throws what [fault] makes of a request before the server does it.
  void _before(_Fault fault, {required bool sharing}) {
    final error = switch (fault) {
      _Fault.offline =>
        sharing
            ? const CollectionSharingTransientException('offline')
            : const GameCollectionRemoteTransientException('offline'),
      _Fault.busy =>
        sharing
            ? const CollectionSharingTransientException('busy', statusCode: 503)
            : const GameCollectionRemoteTransientException(
                'busy',
                statusCode: 503,
              ),
      _Fault.refuse =>
        sharing
            ? const CollectionSharingPermanentException(
                'refused',
                statusCode: 409,
              )
            : const GameCollectionRemotePermanentException(
                'refused',
                statusCode: 409,
              ),
      _Fault.none || _Fault.lost => null,
    };
    if (error == null) return;
    outcomes.add(_Outcome(fault));
    throw error;
  }

  /// Answers [answer], unless [fault] loses it.
  T _answer<T>(_Fault fault, T answer, {required bool sharing}) {
    outcomes.add(_Outcome(fault, answer: answer));
    if (fault == _Fault.lost) throw _lost(sharing: sharing);
    return answer;
  }

  /// Says the op can no longer apply with [error], unless [fault] loses it.
  Never _gone(_Fault fault, Exception error, {required bool sharing}) {
    outcomes.add(_Outcome(fault, gone: true));
    if (fault == _Fault.lost) throw _lost(sharing: sharing);
    throw error;
  }

  static Exception _lost({required bool sharing}) => sharing
      ? const CollectionSharingTransientException('answer lost')
      : const GameCollectionRemoteTransientException('answer lost');

  CollectionEntrySnapshot _snapshotOf(String id) {
    final entry = entries[id]!;
    final at = _base;
    return CollectionEntrySnapshot(
      entry: GameCollection(
        id: id,
        userId: kUserId,
        platformGameId: entry.platformGameId,
        medium: GameMedium.physical,
        quantity: entry.deleted ? 0 : 1,
        deletedAt: entry.deleted ? _stamp() : null,
        createdAt: at,
        updatedAt: _stamp(),
      ),
      copies: [
        if (!entry.deleted)
          CollectionCopy(
            id: 'copy-$id',
            createdAt: at,
            clientRequestId: entry.key,
          ),
      ],
    );
  }
}

class _SharingRemote implements CollectionSharingRemoteDataSource {
  _SharingRemote(this._server);

  final _Server _server;

  @override
  Future<HouseholdMember> setCollectionSharing(
    String householdId, {
    required bool collectionSharing,
  }) async {
    final server = _server;
    final fault = server._begin('PATCH', householdId, null);
    server._before(fault, sharing: true);
    final held = server.memberships[householdId];
    if (held == null) {
      server._gone(
        fault,
        const CollectionSharingNotMemberException('not a member'),
        sharing: true,
      );
    }
    final now = held.sharing == collectionSharing
        ? held
        : (sharing: collectionSharing, stamp: server._stamp());
    server.memberships[householdId] = now;
    return server._answer(
      fault,
      HouseholdMember(
        id: 'm-$householdId',
        userId: kUserId,
        householdId: householdId,
        collectionSharing: now.sharing,
        role: HouseholdRole.householdMember,
        createdAt: _kSeededAt,
        updatedAt: now.stamp,
      ),
      sharing: true,
    );
  }

  @override
  Future<ExcludedGame> excludeGame(
    String householdId,
    String collectionEntryId, {
    bool sendsReason = false,
    String? reason,
  }) async {
    final server = _server;
    if (sendsReason &&
        (reason?.trim().length ?? 0) >
            CollectionSharingRemoteDataSource.maxReasonLength) {
      // Thrown before any request, naming the cap and nothing of the reason,
      // as the real remote does.
      server.outcomes.add(_Outcome(_Fault.none, invalid: true));
      throw ArgumentError('is longer than the server takes', 'reason');
    }
    final fault = server._begin('POST', householdId, collectionEntryId);
    server._before(fault, sharing: true);
    if (server.memberships[householdId] == null) {
      server._gone(
        fault,
        const CollectionSharingNotMemberException('not a member'),
        sharing: true,
      );
    }
    final entry = server.entries[collectionEntryId];
    if (entry == null || entry.deleted) {
      server._gone(
        fault,
        const CollectionSharingEntryNotFoundException('no such entry'),
        sharing: true,
      );
    }
    final key = (householdId, collectionEntryId);
    final trimmed = reason?.trim();
    final sent = trimmed == null || trimmed.isEmpty ? null : trimmed;
    final held = server.exclusions[key];
    if (held == null) {
      server.exclusions[key] = (
        reason: sendsReason ? sent : null,
        at: server._stamp(),
      );
    } else if (sendsReason) {
      server.exclusions[key] = (reason: sent, at: held.at);
    }
    return server._answer(
      fault,
      server._gameOf(householdId, collectionEntryId, server.exclusions[key]!),
      sharing: true,
    );
  }

  @override
  Future<void> restoreExcludedGame(
    String householdId,
    String collectionEntryId,
  ) async {
    final server = _server;
    final fault = server._begin('DELETE', householdId, collectionEntryId);
    server._before(fault, sharing: true);
    if (server.memberships[householdId] == null) {
      server._gone(
        fault,
        const CollectionSharingNotMemberException('not a member'),
        sharing: true,
      );
    }
    final key = (householdId, collectionEntryId);
    final entry = server.entries[collectionEntryId];
    if (entry == null || entry.deleted || !server.exclusions.containsKey(key)) {
      server._gone(
        fault,
        const CollectionSharingNotExcludedException('not excluded'),
        sharing: true,
      );
    }
    server.exclusions.remove(key);
    server._answer<Object?>(fault, null, sharing: true);
  }

  @override
  Future<List<ExcludedGame>> fetchExcludedGames(String householdId) async {
    if (_server.memberships[householdId] == null) {
      throw const CollectionSharingNotMemberException('not a member');
    }
    return _server.excludedGames(householdId);
  }
}

class _CollectionRemote implements GameCollectionRemoteDataSource {
  _CollectionRemote(this._server);

  final _Server _server;

  @override
  Future<CollectionEntrySnapshot> addToCollection({
    required String platformGameId,
    required GameMedium medium,
    int? rating,
    String? comment,
    bool? favorite,
    bool? playAgain,
    CopyDraft? copy,
    String? clientRequestId,
  }) async {
    final server = _server;
    final fault = server._begin('POST', null, null);
    server._before(fault, sharing: false);
    final key = clientRequestId!;
    final id = server._byKey[key] ??= 'srv-${server._byKey.length + 1}';
    server.entries.putIfAbsent(id, () => _ServerEntry(platformGameId, key));
    return server._answer(fault, server._snapshotOf(id), sharing: false);
  }

  @override
  Future<CollectionEntrySnapshot> removeEntry(
    String id, {
    GameRemovalReason? reason,
    PartialDate? removedOn,
  }) async {
    final server = _server;
    final fault = server._begin('DELETE', null, id);
    server._before(fault, sharing: false);
    final entry = server.entries[id]!;
    if (entry.deleted) {
      server._gone(
        fault,
        const GameCollectionAlreadyRemovedException('removed already'),
        sharing: false,
      );
    }
    entry.deleted = true;
    return server._answer(fault, server._snapshotOf(id), sharing: false);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not in the walk');
}

// ── The device ───────────────────────────────────────────────────────────

/// A logger that keeps each line it is given.
class _Log extends BgeLogger {
  _Log(this._lines, String name) : super('walk.$name');

  final List<({String level, String text})> _lines;

  void _keep(
    String level,
    String message,
    Object? error,
    Map<String, dynamic>? context,
  ) => _lines.add((
    level: level,
    text: '$message ${context ?? ''} ${error ?? ''}',
  ));

  @override
  void verbose(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _keep('verbose', message, error, context);

  @override
  void debug(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _keep('debug', message, error, context);

  @override
  void info(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _keep('info', message, error, context);

  @override
  void warn(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _keep('warn', message, error, context);

  @override
  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) => _keep('error', message, error, context);
}

/// The sender the drain and the walk send through: the real one, with what
/// each delivery came to handed to the walk's record.
class _Watched implements SyncOperationSender {
  _Watched(this._inner, this._walk);

  final SyncOperationSender _inner;
  final _Walk _walk;

  @override
  Future<SyncDelivery> deliver(String entryId, SyncOperation operation) =>
      _walk._delivering(entryId, () => _inner.deliver(entryId, operation));

  @override
  Future<SyncDelivery> deliverEntry(SyncQueueEntry entry) =>
      _walk._delivering(entry.id, () => _inner.deliverEntry(entry));
}

class _Walk {
  _Walk._(this.seed, this.db) : random = Random(seed);

  /// A walk seeded with [seed], closed again if seeding it fails, as the
  /// test's teardown only closes one it is given.
  static Future<_Walk> open(int seed) async {
    final walk = _Walk._(seed, inMemoryServerDatabase());
    try {
      await walk._seed();
    } on Object {
      // Seeding opens the repositories and the drain first, synchronously.
      await walk.close();
      rethrow;
    }
    return walk;
  }

  final int seed;
  final Random random;
  final ServerDatabase db;

  /// The device clock, which the queue stamps attempts with and the drain
  /// measures cooldowns on.
  DateTime now = DateTime.utc(2026, 12, 3, 9);

  late final _Server server = _Server(_onRequest);
  final FakeGamePool gamePool = FakeGamePool();
  final List<({String level, String text})> logs = [];
  int _logsChecked = 0;

  /// What the walk found wrong where it couldn't fail at once: inside the
  /// sender's calls, whose throws the sender would judge.
  final List<String> violations = [];

  /// What the walk did, for a failure to print.
  final List<String> steps = [];

  /// The refreshes the recovery asked for since the walk last looked.
  final List<String> refreshes = [];

  late SyncQueueRepositoryImpl queue;
  late HouseholdRepositoryImpl households;
  late GameCollectionRepositoryImpl collection;
  late EventRepositoryImpl events;
  late CollectionSharingRepositoryImpl sharing;
  late _Watched sender;
  late SyncQueueDrain drain;
  late SyncRecovery recovery;

  // The record.
  final Map<String, _Member> members = {
    for (final householdId in _kHouseholds) householdId: _Member(_kSeededAt),
  };

  /// The user's entries, by platform game: each is added at most once.
  final Map<String, _Entry> entries = {};

  /// Every op queued, in queue order, completed ones included; a discarded
  /// one is dropped.
  final List<_Op> ops = [];
  final Map<String, _Op> _byId = {};
  final Map<(String, _Entry), _Row> rows = {};

  /// Whether the user's game pool of each household is still stored.
  final Map<String, bool> gamePools = {
    for (final householdId in _kHouseholds) householdId: true,
  };

  /// `CollectionSharingRepository.excludedGamesMark` as the walk counts it,
  /// for the repository instance now open, and where it stood after each
  /// game's latest settle.
  int mark = 0;
  final Map<(String, String), int> settledAt = {};

  /// The households whose game pools the sender should have asked to read,
  /// in order.
  final List<String> asked = [];

  /// The households whose game pool read the sender has put off, for a
  /// sharing op still to go. The sender keeps them, so a restart drops them.
  final Set<String> owedPoolReads = {};

  /// Where the server need not hold what the user last asked: an op the
  /// server applied was discarded, or an exclusion that sends no reason
  /// landed over a restore that never went out. Households' collection
  /// sharing, and games.
  final Set<String> troubledSharing = {};
  final Set<(String, _Entry)> troubledGames = {};

  _RosterRead? staleRoster;
  final Map<String, ({int mark, List<ExcludedGame> games})> staleLists = {};

  /// Another user's state, as seeded.
  late final String others;

  Future<void> close() async {
    await drain.close();
    await sharing.onDispose();
    await events.onDispose();
    await collection.onDispose();
    await households.onDispose();
    await queue.onDispose();
    await db.close();
  }

  void _open() {
    queue = SyncQueueRepositoryImpl(
      db,
      const LocalClockService(),
      userId: kUserId,
      localNowUtc: () => now,
    );
    households = HouseholdRepositoryImpl(
      db: db,
      currentUserId: () => kUserId,
      syncQueue: queue,
      clock: const LocalClockService(),
    );
    collection = GameCollectionRepositoryImpl(
      db: db,
      syncQueue: queue,
      currentUserId: kUserId,
      clock: const LocalClockService(),
    );
    events = EventRepositoryImpl(
      db,
      userId: kUserId,
      syncQueue: queue,
      clock: const LocalClockService(),
    );
    sharing = CollectionSharingRepositoryImpl(
      db,
      userId: kUserId,
      syncQueue: queue,
      clock: const LocalClockService(),
    );
    sender = _Watched(
      SyncOperationSenderImpl(
        queue: queue,
        households: households,
        householdRemote: FakeHouseholdRemote(
          (_) => throw UnimplementedError('no household is created'),
        ),
        collection: collection,
        collectionRemote: server.collectionRemote,
        events: events,
        eventRemote: FakeEventRemote(
          (_) => throw UnimplementedError('no event is created'),
        ),
        sharing: sharing,
        sharingRemote: server.sharingRemote,
        gamePool: gamePool,
        logger: _Log(logs, 'sender'),
      ),
      this,
    );
    drain = SyncQueueDrain(
      queue: queue,
      sender: sender,
      collection: collection,
      now: () => now,
      logger: _Log(logs, 'drain'),
    );
    recovery = SyncRecovery(
      queue: queue,
      collection: collection,
      households: households,
      events: events,
      drain: () => drain.drainAfterChange(),
      sharing: sharing,
      refreshCollection: () async => refreshes.add('collection'),
      refreshHouseholds: () async => refreshes.add('households'),
      refreshEvents: () async => refreshes.add('events'),
      refreshExcludedGames: (householdId) async =>
          refreshes.add('excluded games of $householdId'),
      logger: _Log(logs, 'recovery'),
    );
  }

  /// The households, the user's and another user's membership of each, the
  /// platform games, each user's stored game pool, and another user's own
  /// waiting sharing change, excluded game and queued ops.
  Future<void> _seed() async {
    _open();
    await GameRepositoryImpl(db, userId: kUserId).cachePlatformGameSummaries([
      for (final (i, platformGameId) in _kPlatformGames.indexed)
        PlatformGameSummary(
          id: platformGameId,
          platformId: 'plat-1',
          platformName: 'Tabletop',
          game: GameSummary(id: 'g-$i', title: 'Game $i'),
        ),
    ]);
    for (final householdId in _kHouseholds) {
      await households.cacheHouseholdWithRoster(
        serverHousehold(id: householdId, name: 'Household $householdId'),
        _roster(householdId, sharing: true, stamp: _kSeededAt),
      );
      for (final userId in [kUserId, _kOtherUserId]) {
        await db
            .into(db.householdGamePoolReadsTable)
            .insert(
              HouseholdGamePoolReadsTableCompanion.insert(
                userId: userId,
                householdId: householdId,
                readAt: now,
              ),
            );
      }
    }
    final otherQueue = SyncQueueRepositoryImpl(
      db,
      const LocalClockService(),
      userId: _kOtherUserId,
      localNowUtc: () => now,
    );
    final otherSharing = CollectionSharingRepositoryImpl(
      db,
      userId: _kOtherUserId,
      syncQueue: otherQueue,
      clock: const LocalClockService(),
    );
    for (final householdId in _kHouseholds) {
      await otherSharing.setCollectionSharing(householdId, on: false);
      await otherSharing.excludeGames(householdId, [
        _itemOf('their-entry', 'pg-1', userId: _kOtherUserId),
      ]);
      await otherSharing.setExclusionReason(
        householdId,
        'their-entry',
        '${_kNote}theirs',
      );
    }
    await otherSharing.onDispose();
    await otherQueue.onDispose();
    others = await _othersNow();
  }

  /// A household's roster as the server holds it: the user, with
  /// [sharing] as stamped at [stamp], and another member.
  List<HouseholdMember> _roster(
    String householdId, {
    required bool sharing,
    required DateTime stamp,
  }) => [
    HouseholdMember(
      id: 'm-$householdId',
      userId: kUserId,
      householdId: householdId,
      collectionSharing: sharing,
      role: HouseholdRole.householdMember,
      createdAt: _kSeededAt,
      updatedAt: stamp,
    ),
    HouseholdMember(
      id: 'm-$householdId-other',
      userId: _kOtherUserId,
      householdId: householdId,
      role: HouseholdRole.householdMember,
      createdAt: _kSeededAt,
      updatedAt: _kSeededAt,
    ),
  ];

  static GameCollectionListItem _itemOf(
    String entryId,
    String platformGameId, {
    String userId = kUserId,
  }) {
    final index = _kPlatformGames.indexOf(platformGameId);
    return GameCollectionListItem(
      entry: GameCollection(
        id: entryId,
        userId: userId,
        platformGameId: platformGameId,
        medium: GameMedium.physical,
        createdAt: _kSeededAt,
        updatedAt: _kSeededAt,
      ),
      gameId: 'g-$index',
      title: 'Game $index',
      platformName: 'Tabletop',
    );
  }

  // ── The walk ───────────────────────────────────────────────────────────

  Future<void> run(int stepCount, {required bool giveUp}) async {
    for (var step = 0; step < stepCount; step++) {
      now = now.add(Duration(seconds: 1 + random.nextInt(90)));
      steps.add('$step:');
      try {
        await _move();
      } on TestFailure {
        rethrow;
      } on Object catch (error, stackTrace) {
        fail('step $step threw $error; ${_describe()}\n$stackTrace');
      }
      await _check('after step $step');
    }
    if (giveUp) {
      await _giveEverythingUp();
    } else {
      await _sendEverything();
    }
  }

  Future<void> _move() async {
    final options = <(int, Future<void> Function())>[];
    void offer(int weight, Future<void> Function() move) =>
        options.add((weight, move));

    final present = [
      for (final householdId in _kHouseholds)
        if (members[householdId]!.present) householdId,
    ];
    final live = [
      for (final entry in entries.values)
        if (!entry.gone && !entry.removed) entry,
    ];
    for (final householdId in present) {
      offer(4, () => _toggle(householdId));
      for (final entry in live) {
        final row = rows[(householdId, entry)];
        if (row == null || row.state == ExcludedGameState.waitingToRestore) {
          offer(2, () => _exclude(householdId, entry));
        }
      }
    }
    for (final MapEntry(key: (householdId, entry), value: row)
        in rows.entries) {
      if (row.state == ExcludedGameState.waitingToRestore) continue;
      offer(2, () => _setReason(householdId, entry));
      offer(2, () => _restore(householdId, entry));
    }
    for (final platformGameId in _kPlatformGames) {
      if (!entries.containsKey(platformGameId)) {
        offer(2, () => _add(platformGameId));
      }
    }
    // Seldom, as an entry removed stays gone, with its games.
    for (final entry in live) {
      if (entry.landed && random.nextInt(8) == 0) {
        offer(1, () => _remove(entry));
      }
    }
    // The user leaves one household at most, and seldom.
    if (server.memberships.values.every((held) => held != null) &&
        random.nextInt(4) == 0) {
      final householdId = _kHouseholds[random.nextInt(_kHouseholds.length)];
      offer(1, () => _leave(householdId));
    }
    offer(14, _drainPass);
    if (staleRoster == null) {
      offer(2, _startRosterRead);
    } else {
      offer(3, _landRosterRead);
    }
    for (final householdId in present) {
      if (staleLists.containsKey(householdId)) {
        offer(2, () => _landListRead(householdId));
      } else if (server.memberships[householdId] != null) {
        offer(1, () => _startListRead(householdId));
        offer(1, () => _freshList(householdId));
      }
    }
    offer(1, _freshRoster);
    final stuck = [
      for (final op in ops)
        if (op.stuck) op,
    ];
    if (stuck.isNotEmpty) {
      offer(3, () => _discard(stuck[random.nextInt(stuck.length)]));
      offer(2, () => _retry(stuck[random.nextInt(stuck.length)]));
    }
    offer(1, _restart);
    offer(1, _prune);
    offer(2, _waitLong);

    final total = options.fold(0, (sum, option) => sum + option.$1);
    var roll = random.nextInt(total);
    for (final (weight, move) in options) {
      if (roll < weight) return move();
      roll -= weight;
    }
  }

  // ── The user's moves ───────────────────────────────────────────────────

  Future<void> _toggle(String householdId) async {
    final member = members[householdId]!;
    final on = !(member.pending ?? member.atRest);
    steps.add('turn collection sharing with $householdId to $on');
    final queued = await sharing.setCollectionSharing(householdId, on: on);
    member.pending = on;
    _queued(
      _Op(queued.syncQueueId, _Kind.share, household: householdId, on: on),
    );
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _exclude(String householdId, _Entry entry) async {
    steps.add('exclude ${entry.id} from $householdId');
    final made = await sharing.excludeGames(householdId, [
      _itemOf(entry.id, entry.platformGameId),
    ]);
    expect(made, hasLength(1), reason: _describe());
    final key = (householdId, entry);
    rows[key] = _Row(
      ExcludedGameState.waitingToExclude,
      null,
      rows[key]?.excludedAt,
    );
    final queued = made.single;
    _queued(
      _Op(
        queued.syncQueueId,
        _Kind.exclude,
        household: householdId,
        entry: entry,
      ),
    );
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _setReason(String householdId, _Entry entry) async {
    final given = _kReasons[random.nextInt(_kReasons.length)];
    final trimmed = given?.trim();
    final stored = trimmed == null || trimmed.isEmpty ? null : trimmed;
    steps.add(
      'give ${entry.id} in $householdId the reason ${_shortReason(stored)}',
    );
    final queued = await sharing.setExclusionReason(
      householdId,
      entry.id,
      given,
    );
    rows[(householdId, entry)]!
      ..reason = stored
      ..state = ExcludedGameState.waitingToExclude;
    _queued(
      _Op(
        queued.syncQueueId,
        _Kind.exclude,
        household: householdId,
        entry: entry,
        sendsReason: true,
        reason: stored,
      ),
    );
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _restore(String householdId, _Entry entry) async {
    steps.add('put ${entry.id} back in $householdId');
    final queued = await sharing.restoreExcludedGame(householdId, entry.id);
    final key = (householdId, entry);
    final row = rows[key]!;
    if (row.excludedAt == null) {
      rows.remove(key);
    } else {
      row.state = ExcludedGameState.waitingToRestore;
    }
    _queued(
      _Op(
        queued.syncQueueId,
        _Kind.restore,
        household: householdId,
        entry: entry,
      ),
    );
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _add(String platformGameId) async {
    final added = await collection.addToCollection(
      platformGameId: platformGameId,
      medium: GameMedium.physical,
    );
    final entry = _Entry(added.entry.id, platformGameId);
    steps.add('add $platformGameId as ${entry.id}');
    entries[platformGameId] = entry;
    final queued = added.queued.single;
    _queued(_Op(queued.syncQueueId, _Kind.add, entry: entry));
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _remove(_Entry entry) async {
    steps.add('remove ${entry.id}');
    final queued = (await collection.removeFromCollection(entry.id))!;
    entry.removed = true;
    _queued(_Op(queued.syncQueueId, _Kind.remove, entry: entry));
    await _maybeSendNow(queued.syncQueueId, queued.operation);
  }

  Future<void> _leave(String householdId) async {
    steps.add('leave $householdId on another device');
    server.leave(householdId);
  }

  void _queued(_Op op) {
    ops.add(op);
    _byId[op.id] = op;
  }

  /// Sends the op just queued at once, as the write's caller does, some of
  /// the time.
  Future<void> _maybeSendNow(String id, SyncOperation operation) async {
    if (random.nextInt(3) != 0) return;
    server.fault = _faults();
    steps.add('  and send it now');
    await sender.deliver(id, operation);
  }

  // ── The connection, the drain and the clock ────────────────────────────

  /// Some passes run on a good connection, some on a poor one.
  _Fault Function() _faults() {
    final poor = random.nextBool();
    return () {
      final roll = random.nextInt(100);
      if (!poor) return roll < 6 ? _Fault.refuse : _Fault.none;
      return switch (roll) {
        < 15 => _Fault.offline,
        < 30 => _Fault.lost,
        < 45 => _Fault.busy,
        < 55 => _Fault.refuse,
        _ => _Fault.none,
      };
    };
  }

  Future<void> _drainPass() async {
    server.fault = _faults();
    final failing = random.nextInt(5) == 0;
    gamePool.failure = failing ? StateError('the game pool is out') : null;
    steps.add('a drain pass${failing ? ', game pool reads failing' : ''}');
    await drain.drain();
  }

  Future<void> _waitLong() async {
    final by = Duration(minutes: 30 + random.nextInt(12 * 60));
    steps.add('wait $by');
    now = now.add(by);
  }

  Future<void> _prune() async {
    steps.add('prune the completed ops');
    await queue.purgeCompleted();
  }

  /// Closes the session's drain and repositories and opens new ones over
  /// the same database: an app restart. A read in flight goes with them.
  Future<void> _restart() async {
    steps.add('restart');
    await drain.close();
    await sharing.onDispose();
    await events.onDispose();
    await collection.onDispose();
    await households.onDispose();
    await queue.onDispose();
    _open();
    mark = 0;
    settledAt.clear();
    owedPoolReads.clear();
    staleRoster = null;
    staleLists.clear();
  }

  // ── What each delivery came to ─────────────────────────────────────────

  Future<SyncDelivery> _delivering(
    String id,
    Future<SyncDelivery> Function() send,
  ) async {
    server
      ..delivering = id
      ..outcomes.clear();
    final delivery = await send();
    final outcomes = [...server.outcomes];
    server.delivering = null;
    try {
      _delivered(id, delivery, outcomes);
      if (outcomes.isNotEmpty) {
        _readGamePoolOnceLast(
          _byId[id]!,
          landed: delivery is SyncDelivered,
        );
      }
    } on Object catch (error, stackTrace) {
      violations.add('$error\n$stackTrace');
    }
    return delivery;
  }

  /// Checks a request as the server receives it. Throwing here would be
  /// judged by the sender, so what is wrong is kept for the step's check.
  void _onRequest(String method, String? householdId, String? entryId) {
    final id = server.delivering;
    final op = id == null ? null : _byId[id];
    if (op == null || op.completed) {
      violations.add(
        '$method $householdId $entryId went out for $id, which is not '
        'outstanding',
      );
      return;
    }
    final at = ops.indexOf(op);
    for (final earlier in ops.take(at)) {
      if (!earlier.completed && !earlier.stuck && earlier.lane == op.lane) {
        violations.add('$op went out ahead of $earlier');
      }
    }
    if (op.ofGame) {
      final entry = op.entry!;
      if (!entry.landed || entryId != entry.id || householdId != op.household) {
        violations.add(
          '$op went out as $method $householdId $entryId, not under the id '
          'the server gave its entry',
        );
      }
    }
  }

  void _delivered(String id, SyncDelivery delivery, List<_Outcome> outcomes) {
    if (outcomes.isEmpty) {
      expect(delivery, isA<SyncNotClaimed>(), reason: 'nothing was sent');
      return;
    }
    expect(outcomes, hasLength(1), reason: 'one request for $id');
    final op = _byId[id]!;
    final outcome = outcomes.single;
    final came = outcome.invalid ? 'not sendable' : outcome.fault.name;
    steps.add('  $op: $came${outcome.gone ? ' (gone)' : ''}');
    // Only a write the server applied: an answer that the op can no longer
    // apply changed nothing there, lost or not.
    if (!outcome.invalid && !outcome.gone && outcome.fault == _Fault.lost) {
      op.reached = true;
    }
    if (outcome.invalid || outcome.fault == _Fault.refuse) {
      expect(delivery, isA<SyncParked>(), reason: '$op');
      op
        ..retryCount = max(op.retryCount, SyncQueueEntry.maxRetries)
        ..failed = true;
      _stuck(op);
      return;
    }
    switch (outcome.fault) {
      case _Fault.offline || _Fault.lost:
        expect(
          delivery,
          isA<SyncFailed>().having(
            (failed) => failed.failure,
            'failure',
            SyncFailure.unreachable,
          ),
          reason: '$op',
        );
        op.failed = false;
      case _Fault.busy:
        expect(
          delivery,
          isA<SyncFailed>().having(
            (failed) => failed.failure,
            'failure',
            SyncFailure.serverError,
          ),
          reason: '$op',
        );
        op
          ..retryCount += 1
          ..failed = true;
        if (op.stuck) _stuck(op);
      case _Fault.none:
        expect(delivery, isA<SyncDelivered>(), reason: '$op');
        _settle(op, outcome);
      case _Fault.refuse:
        throw StateError('Unreachable: a refusal parks');
    }
  }

  void _settle(_Op op, _Outcome outcome) {
    final entry = op.entry;
    switch (op.kind) {
      case _Kind.add:
        final answer = outcome.answer! as CollectionEntrySnapshot;
        entry!
          ..id = answer.entry.id
          ..landed = true;
        op.completed = true;
      case _Kind.remove:
        entry!.gone = true;
        op.completed = true;
        // The server lists no exclusion of a removed entry: each of its
        // games is what the ops still queued for it leave over none.
        for (final key in [
          for (final key in rows.keys)
            if (identical(key.$2, entry)) key,
        ]) {
          _reflect(key, [
            for (final queued in ops)
              if (!queued.completed &&
                  queued.ofGame &&
                  queued.household == key.$1 &&
                  identical(queued.entry, entry))
                queued,
          ], serverHoldsNone: true);
        }
      case _Kind.share:
        if (outcome.gone) {
          _settleGone(op);
        } else {
          _settleSharing(op, outcome.answer! as HouseholdMember);
        }
      case _Kind.exclude:
        if (outcome.gone) {
          _settleGone(op);
        } else {
          _settleExcluded(op, outcome.answer! as ExcludedGame);
        }
      case _Kind.restore:
        // Gone or not, the server holds no exclusion of the game.
        _settleRestored(op);
    }
  }

  /// Reads [op]'s household's game pool, as the sender does once a sharing
  /// op has come back from the server: owed when it [landed], and paid once
  /// no other sharing op for the household is outstanding and not stuck.
  void _readGamePoolOnceLast(_Op op, {required bool landed}) {
    if (!op.ofSharing) return;
    final household = op.household!;
    if (landed) owedPoolReads.add(household);
    if (!owedPoolReads.contains(household)) return;
    final stillToGo = ops.any(
      (other) =>
          !identical(other, op) &&
          other.ofSharing &&
          other.household == household &&
          !other.completed &&
          !other.stuck,
    );
    if (stillToGo) return;
    owedPoolReads.remove(household);
    asked.add(household);
  }

  // ── The repositories' rules, as documented ─────────────────────────────

  /// The outstanding ops of [op]'s record, [op] listed whatever its status,
  /// before it and after it in queue order.
  ({List<_Op> earlier, List<_Op> later}) _placed(_Op op) {
    final ofRecord = [
      for (final other in ops)
        if ((identical(other, op) || !other.completed) && other.sameRecord(op))
          other,
    ];
    final at = ofRecord.indexOf(op);
    return (
      earlier: ofRecord.sublist(0, at < 0 ? 0 : at),
      later: ofRecord.sublist(at + 1),
    );
  }

  /// Completes each earlier op in [earlier] that [op], landed, makes moot,
  /// and returns those it leaves standing: for an exclusion that sends no
  /// reason, the reason changes since the last restore among them; for any
  /// other op, none.
  ///
  /// Where such an exclusion makes moot a restore, or a reason change a
  /// restore followed, the server keeps the reason it held, which the
  /// user's order would have cleared: the game no longer holds what the
  /// user last asked.
  List<_Op> _supersede(_Op op, List<_Op> earlier) {
    var standing = const <_Op>[];
    if (op.kind == _Kind.exclude && !op.sendsReason) {
      final restoredAt = earlier.lastIndexWhere(
        (other) => other.kind == _Kind.restore,
      );
      standing = [
        for (final other in earlier.skip(restoredAt + 1))
          if (other.kind == _Kind.exclude && other.sendsReason) other,
      ];
      if (restoredAt >= 0) _trouble(op);
    }
    for (final other in earlier) {
      if (standing.contains(other)) continue;
      other.completed = true;
      steps.add('  $other is moot now');
    }
    return standing;
  }

  void _settleSharing(_Op op, HouseholdMember member) {
    final placed = _placed(op);
    _supersede(op, placed.earlier);
    final held = members[op.household]!;
    if (held.present) {
      if (placed.later.isEmpty) held.pending = null;
      // Written only over a row stamped no later.
      if (!member.updatedAt.isBefore(held.stamp)) {
        held
          ..atRest = member.collectionSharing
          ..stamp = member.updatedAt;
      }
    }
    op.completed = true;
  }

  void _settleExcluded(_Op op, ExcludedGame game) {
    final placed = _placed(op);
    final standing = [..._supersede(op, placed.earlier), ...placed.later];
    final key = (op.household!, op.entry!);
    if (members[op.household]!.present) {
      final row = rows[key];
      if (standing.isEmpty || row == null) {
        rows[key] = _Row(
          ExcludedGameState.excluded,
          game.reason,
          game.excludedAt,
        );
      } else {
        row.excludedAt = game.excludedAt;
      }
      if (standing.isNotEmpty) {
        _reflect(key, standing, serverHoldsNone: false);
      }
    }
    _countSettle(op);
    op.completed = true;
  }

  void _settleRestored(_Op op) {
    final placed = _placed(op);
    _supersede(op, placed.earlier);
    final key = (op.household!, op.entry!);
    if (members[op.household]!.present) {
      if (placed.later.isEmpty) {
        rows.remove(key);
      } else {
        _reflect(key, placed.later, serverHoldsNone: true);
      }
    }
    _countSettle(op);
    op.completed = true;
  }

  void _settleGone(_Op op) {
    final placed = _placed(op);
    if (members[op.household]!.present) {
      _undo(op, placed, serverHoldsNone: true);
    }
    if (op.ofGame) _countSettle(op);
    op.completed = true;
  }

  void _countSettle(_Op op) {
    settledAt[(op.household!, op.entry!.id)] = ++mark;
  }

  void _undo(
    _Op op,
    ({List<_Op> earlier, List<_Op> later}) placed, {
    required bool serverHoldsNone,
  }) {
    if (op.kind == _Kind.share) {
      if (placed.later.isNotEmpty) return;
      members[op.household]!.pending = placed.earlier.lastOrNull?.on;
      return;
    }
    final key = (op.household!, op.entry!);
    // A discard leaves every op left standing, in queue order, over what the
    // server last said; a game gone from the server, the later ops over none.
    _reflect(
      key,
      serverHoldsNone && placed.later.isNotEmpty
          ? placed.later
          : [...placed.earlier, ...placed.later],
      serverHoldsNone: serverHoldsNone,
    );
  }

  /// What [ops], applied in order, leave of the row of [key] over what the
  /// server last said of it, or none when [serverHoldsNone]. A game with no
  /// row is left with none, unless [ops] leave it waiting to be excluded and
  /// its entry is still on this device, to build the row from.
  void _reflect(
    (String, _Entry) key,
    List<_Op> ops, {
    required bool serverHoldsNone,
  }) {
    final row = rows[key];
    if (row == null) {
      if (ops.lastOrNull?.kind == _Kind.exclude && !key.$2.gone) {
        rows[key] = _Row(
          ExcludedGameState.waitingToExclude,
          _reasonAfter(ops, null, serverReason: null),
          null,
        );
      }
      return;
    }
    final excludedAt = serverHoldsNone ? null : row.excludedAt;
    final last = ops.lastOrNull;
    if (last?.kind == _Kind.exclude) {
      rows[key] = _Row(
        ExcludedGameState.waitingToExclude,
        _reasonAfter(ops, excludedAt, serverReason: row.reason),
        excludedAt,
      );
    } else if (excludedAt == null) {
      rows.remove(key);
    } else {
      rows[key] = _Row(
        last?.kind == _Kind.restore
            ? ExcludedGameState.waitingToRestore
            : ExcludedGameState.excluded,
        row.reason,
        excludedAt,
      );
    }
  }

  static String? _reasonAfter(
    List<_Op> ops,
    DateTime? excludedAt, {
    required String? serverReason,
  }) {
    for (final op in ops.reversed) {
      if (op.kind == _Kind.exclude && op.sendsReason) return op.reason;
      if (op.kind == _Kind.restore) return null;
    }
    return excludedAt == null ? null : serverReason;
  }

  /// A whole list of the excluded games of [householdId], requested when the
  /// mark stood at [since], stored now.
  void _storeList(String householdId, List<ExcludedGame> games, int since) {
    if (!members[householdId]!.present) return;
    final settledAfter = {
      for (final MapEntry(key: (household, entryId), value: at)
          in settledAt.entries)
        if (household == householdId && at > since) entryId,
    };
    final listed = {for (final game in games) game.collectionEntryId};
    rows.removeWhere(
      (key, row) =>
          key.$1 == householdId &&
          row.state == ExcludedGameState.excluded &&
          !listed.contains(key.$2.id) &&
          !settledAfter.contains(key.$2.id),
    );
    for (final game in games) {
      if (settledAfter.contains(game.collectionEntryId)) continue;
      final entry = entries.values.singleWhere(
        (entry) => entry.id == game.collectionEntryId,
      );
      final key = (householdId, entry);
      final row = rows[key];
      if (row != null && row.state != ExcludedGameState.excluded) continue;
      rows[key] = _Row(
        ExcludedGameState.excluded,
        game.reason,
        game.excludedAt,
      );
      // A game with no row whose ops still wait is what the server holds
      // with them applied.
      final waiting = [
        for (final op in ops)
          if (op.ofGame &&
              op.household == householdId &&
              identical(op.entry, entry) &&
              !op.completed)
            op,
      ];
      if (row == null && waiting.isNotEmpty) {
        _reflect(key, waiting, serverHoldsNone: false);
      }
    }
  }

  /// A roster [read] stored now. A household whose membership this device no
  /// longer holds isn't written: a read that started before the membership
  /// was purged here would bring it back, which is the household refresh's
  /// own ordering (#268), not what this walk is about.
  Future<void> _storeRoster(_RosterRead read) async {
    for (final (:householdId, :sharing, :stamp) in read.snapshot) {
      final member = members[householdId]!;
      if (!member.present) continue;
      await households.cacheHouseholdWithRoster(
        serverHousehold(id: householdId, name: 'Household $householdId'),
        _roster(householdId, sharing: sharing, stamp: stamp),
      );
      if (!stamp.isBefore(member.stamp)) {
        member
          ..atRest = sharing
          ..stamp = stamp;
      }
    }
    final listed = {for (final held in read.snapshot) held.householdId};
    final purged = await households.purgeHouseholdsAbsentFrom(
      listed,
      purgeable: read.purgeable,
    );
    final expected = {
      for (final householdId in _kHouseholds)
        if (members[householdId]!.present &&
            read.present.contains(householdId) &&
            !listed.contains(householdId))
          householdId,
    };
    expect(purged, expected, reason: _describe());
    for (final householdId in expected) {
      members[householdId]!.present = false;
      rows.removeWhere((key, _) => key.$1 == householdId);
      gamePools[householdId] = false;
    }
  }

  // ── Reads ──────────────────────────────────────────────────────────────

  Future<_RosterRead> _readRoster() async {
    final present = {
      for (final householdId in _kHouseholds)
        if (members[householdId]!.present) householdId,
    };
    final purgeable = await households.purgeableMemberships();
    expect(
      purgeable,
      {for (final householdId in present) householdId: 'm-$householdId'},
      reason: 'the memberships a roster read may purge; ${_describe()}',
    );
    return (purgeable: purgeable, present: present, snapshot: server.roster());
  }

  Future<void> _startRosterRead() async {
    steps.add('start a roster read');
    staleRoster = await _readRoster();
  }

  Future<void> _landRosterRead() async {
    steps.add('the roster read lands');
    final read = staleRoster!;
    staleRoster = null;
    await _storeRoster(read);
  }

  Future<void> _freshRoster() async {
    steps.add('read the roster');
    await _storeRoster(await _readRoster());
  }

  Future<({int mark, List<ExcludedGame> games})> _readList(
    String householdId,
  ) async {
    final since = await sharing.excludedGamesMark();
    expect(since, mark, reason: _describe());
    return (
      mark: since,
      games: await server.sharingRemote.fetchExcludedGames(householdId),
    );
  }

  Future<void> _startListRead(String householdId) async {
    steps.add('start a read of the excluded games of $householdId');
    staleLists[householdId] = await _readList(householdId);
  }

  Future<void> _landListRead(String householdId) async {
    steps.add('the read of the excluded games of $householdId lands');
    final read = staleLists.remove(householdId)!;
    await _storeListRead(householdId, read);
  }

  Future<void> _freshList(String householdId) async {
    steps.add('read the excluded games of $householdId');
    await _storeListRead(householdId, await _readList(householdId));
  }

  Future<void> _storeListRead(
    String householdId,
    ({int mark, List<ExcludedGame> games}) read,
  ) async {
    await sharing.cacheExcludedGames(
      householdId,
      read.games,
      settledSince: read.mark,
    );
    _storeList(householdId, read.games, read.mark);
  }

  Future<void> _landStaleReads() async {
    if (staleRoster != null) await _landRosterRead();
    for (final householdId in [...staleLists.keys]) {
      await _landListRead(householdId);
    }
  }

  Future<void> _freshEverything() async {
    await _freshRoster();
    for (final householdId in _kHouseholds) {
      if (members[householdId]!.present) await _freshList(householdId);
    }
  }

  // ── Stuck ops ──────────────────────────────────────────────────────────

  /// Retries [op] by hand, with the server's faults from then on drawn by
  /// [faults], or at random.
  Future<void> _retry(_Op op, {_Fault Function()? faults}) async {
    steps.add('retry $op');
    op
      ..retryCount = 0
      ..failed = false;
    server.fault = faults ?? _faults();
    final sent = await recovery.retry(op.id);
    expect(sent, !op.stuck, reason: _describe());
  }

  /// Discards [op] from the stuck ops screen, then reads what the recovery
  /// asked to be refreshed, unless that read fails, as offline, which leaves
  /// what the discard did on its own to be checked.
  Future<void> _discard(_Op op) async {
    steps.add('discard $op');
    refreshes.clear();
    await recovery.discard(op.id);
    // A sharing change or a game's op the server never applied leaves the
    // server as the ops left make it.
    if (op.reached || !op.ofSharing) _trouble(op);
    final entry = op.entry;
    switch (op.kind) {
      case _Kind.share || _Kind.exclude || _Kind.restore:
        final placed = _placed(op);
        _drop(op);
        if (members[op.household]!.present) {
          _undo(op, placed, serverHoldsNone: false);
        }
      case _Kind.add:
        // The entry never reached this device's server copy: it goes, with
        // every exclusion of it.
        entry!.gone = true;
        for (final other in [...ops]) {
          if (identical(other.entry, entry) && !other.completed) _drop(other);
        }
        rows.removeWhere((key, _) => identical(key.$2, entry));
      case _Kind.remove:
        _drop(op);
        entry!.removed = false;
    }
    await pumpEventQueue();
    final expected = switch (op.kind) {
      _Kind.share => 'households',
      _Kind.exclude || _Kind.restore => 'excluded games of ${op.household}',
      _Kind.add || _Kind.remove => 'collection',
    };
    expect(refreshes, [expected], reason: _describe());
    if (random.nextInt(3) == 0) {
      steps.add('  and the refresh after it fails: offline');
      return;
    }
    switch (op.kind) {
      case _Kind.share:
        await _freshRoster();
      case _Kind.exclude || _Kind.restore:
        if (members[op.household]!.present &&
            server.memberships[op.household] != null) {
          await _freshList(op.household!);
        }
      case _Kind.add || _Kind.remove:
        break;
    }
  }

  void _drop(_Op op) {
    ops.remove(op);
    _byId.remove(op.id);
  }

  /// [op] is stuck. An entry's add or removal stuck troubles the entry; a
  /// sharing change or a game's op troubles nothing
  /// ([_expectWhatTheUserAsked]).
  void _stuck(_Op op) {
    if (!op.ofSharing) _trouble(op);
  }

  void _trouble(_Op op) {
    final entry = op.entry;
    switch (op.kind) {
      case _Kind.share:
        troubledSharing.add(op.household!);
      case _Kind.exclude || _Kind.restore:
        troubledGames.add((op.household!, entry!));
      case _Kind.add || _Kind.remove:
        entry!.troubled = true;
    }
  }

  // ── The endings ────────────────────────────────────────────────────────

  /// The connection holds, and every stuck op is retried, except one whose
  /// reason the server won't take, which is discarded, until nothing is
  /// queued.
  Future<void> _sendEverything() async {
    steps.add('the end: everything is sent');
    await _landStaleReads();
    server.fault = () => _Fault.none;
    gamePool.failure = null;
    for (var round = 0; ops.any((op) => !op.completed); round++) {
      expect(round, lessThan(30), reason: 'still queued; ${_describe()}');
      for (final op in [
        for (final op in ops)
          if (op.stuck) op,
      ]) {
        if (!ops.contains(op) || !op.stuck) continue;
        if (op.overLong) {
          await _discard(op);
        } else {
          // The connection holds through the ending.
          await _retry(op, faults: () => _Fault.none);
        }
        await _check('the end, round $round');
      }
      now = now.add(const Duration(hours: 12));
      await drain.drain();
      await _check('the end, round $round');
    }
    await _freshEverything();
    await _check('the end, read fresh');
    _expectServer();
    _expectWhatTheUserAsked();
  }

  /// Every write is refused, and every op the refusal parks is discarded,
  /// until nothing is queued.
  Future<void> _giveEverythingUp() async {
    steps.add('the end: everything is given up');
    await _landStaleReads();
    server.fault = () => _Fault.refuse;
    gamePool.failure = null;
    for (var round = 0; ops.any((op) => !op.completed); round++) {
      expect(round, lessThan(30), reason: 'still queued; ${_describe()}');
      now = now.add(const Duration(hours: 12));
      await drain.drain();
      await _check('the end, round $round');
      for (final op in [
        for (final op in ops)
          if (op.stuck) op,
      ]) {
        if (!ops.contains(op) || !op.stuck) continue;
        await _discard(op);
        await _check('the end, round $round');
      }
    }
    await _freshEverything();
    await _check('the end, read fresh');
    _expectServer();
  }

  /// This device, read fresh, holds what the server holds.
  void _expectServer() {
    final why = _describe();
    for (final householdId in _kHouseholds) {
      final held = server.memberships[householdId];
      final member = members[householdId]!;
      if (held == null) {
        expect(member.present, isFalse, reason: '$householdId; $why');
        continue;
      }
      expect(member.present, isTrue, reason: '$householdId; $why');
      expect(
        (member.atRest, member.stamp, member.pending),
        (held.sharing, held.stamp, null),
        reason: '$householdId; $why',
      );
      expect(
        {
          for (final MapEntry(key: (household, entry), value: row)
              in rows.entries)
            if (household == householdId)
              entry.id: (row.state, row.reason, row.excludedAt),
        },
        {
          for (final game in server.excludedGames(householdId))
            game.collectionEntryId: (
              ExcludedGameState.excluded,
              game.reason,
              game.excludedAt,
            ),
        },
        reason: '$householdId; $why',
      );
    }
  }

  /// The server holds what the user last asked, wherever nothing troubled
  /// it ([troubledSharing], [troubledGames]): the last collection sharing
  /// they chose, and for each game, whether they last excluded it or put it
  /// back, and the reason they last gave since. An op stuck on the way
  /// troubles nothing: retried, it goes out ahead of every later op of its
  /// own, and a later one that lands first makes it moot.
  void _expectWhatTheUserAsked() {
    final why = _describe();
    for (final householdId in _kHouseholds) {
      final held = server.memberships[householdId];
      if (held == null) continue;
      if (!troubledSharing.contains(householdId)) {
        final toggles = [
          for (final op in ops)
            if (op.kind == _Kind.share && op.household == householdId) op,
        ];
        if (toggles.isNotEmpty) {
          expect(
            held.sharing,
            toggles.last.on,
            reason: 'collection sharing with $householdId; $why',
          );
        }
      }
      for (final entry in entries.values) {
        if (!entry.landed ||
            entry.removed ||
            entry.gone ||
            entry.troubled ||
            troubledGames.contains((householdId, entry))) {
          continue;
        }
        final record = [
          for (final op in ops)
            if (op.ofGame &&
                op.household == householdId &&
                identical(op.entry, entry))
              op,
        ];
        if (record.isEmpty) continue;
        final excluded = record.last.kind == _Kind.exclude;
        final exclusion = server.exclusions[(householdId, entry.id)];
        expect(
          (exclusion != null, exclusion?.reason),
          (
            excluded,
            excluded ? _reasonAfter(record, null, serverReason: null) : null,
          ),
          reason: '${entry.id} in $householdId; $why',
        );
      }
    }
  }

  // ── The check ──────────────────────────────────────────────────────────

  String _describe() {
    final shown = steps.length > 120
        ? steps.sublist(steps.length - 120)
        : steps;
    final cut = shown.length < steps.length
        ? ' (the last ${shown.length} lines)'
        : '';
    return 'seed $seed; the walk so far$cut:\n  ${shown.join('\n  ')}';
  }

  Future<String> _othersNow() async {
    final members = [
      for (final member in await db.select(db.householdMembersTable).get())
        if (member.userId == _kOtherUserId)
          [
            member.id,
            member.collectionSharing,
            member.pendingCollectionSharing,
            member.updatedAt.toUtc(),
          ].join(' '),
    ]..sort();
    final excluded = [
      for (final row in await db.select(db.householdExcludedGamesTable).get())
        if (row.memberId.endsWith('-other'))
          [
            row.memberId,
            row.collectionEntryId,
            row.state,
            row.reason,
            row.excludedAt,
          ].join(' '),
    ]..sort();
    final queued = [
      for (final row in await db.select(db.syncQueueTable).get())
        if (row.userId == _kOtherUserId)
          '${row.id} ${row.status} ${row.retryCount} ${row.payload}',
    ]..sort();
    final gamePools = [
      for (final row in await db.select(db.householdGamePoolReadsTable).get())
        if (row.userId == _kOtherUserId) row.householdId,
    ]..sort();
    return [...members, ...excluded, ...queued, ...gamePools].join('\n');
  }

  Future<void> _check(String when) async {
    final why = '$when; ${_describe()}';
    expect(violations, isEmpty, reason: why);

    // No reason reaches a log, and nothing is logged as an error.
    for (final line in logs.skip(_logsChecked)) {
      expect(line.text, isNot(contains(_kNote)), reason: why);
      expect(line.level, isNot('error'), reason: '${line.text}; $why');
    }
    _logsChecked = logs.length;

    // The user's member rows.
    final memberRows = await db.select(db.householdMembersTable).get();
    expect(
      {
        for (final row in memberRows)
          if (row.userId == kUserId)
            row.householdId: (
              row.id,
              row.collectionSharing,
              row.updatedAt.toUtc(),
              row.pendingCollectionSharing,
            ),
      },
      {
        for (final MapEntry(key: householdId, value: member) in members.entries)
          if (member.present)
            householdId: (
              'm-$householdId',
              member.atRest,
              member.stamp,
              member.pending,
            ),
      },
      reason: 'member rows; $why',
    );

    // The user's excluded games.
    final ownMembers = {
      for (final row in memberRows)
        if (row.userId == kUserId) row.id,
    };
    expect(
      {
        for (final row in await db.select(db.householdExcludedGamesTable).get())
          if (ownMembers.contains(row.memberId))
            (row.householdId, row.collectionEntryId): (
              row.memberId,
              row.state,
              row.reason,
              row.excludedAt?.toUtc(),
            ),
      },
      {
        for (final MapEntry(key: (householdId, entry), value: row)
            in rows.entries)
          (householdId, entry.id): (
            'm-$householdId',
            row.state.name,
            row.reason,
            row.excludedAt,
          ),
      },
      reason: 'excluded games; $why',
    );

    // The queue.
    final queued = await db.select(db.syncQueueTable).get();
    for (final row in queued) {
      expect(row.lastError ?? '', isNot(contains(_kNote)), reason: why);
    }
    expect(
      {
        for (final row in queued)
          if (row.userId == kUserId && row.status != 'completed')
            row.id:
                '${row.status} ${row.retryCount} '
                '${_describeQueued(SyncOperation.deserialize(row.payload))}',
      },
      {
        for (final op in ops)
          if (!op.completed)
            op.id:
                '${op.failed ? 'failed' : 'pending'} ${op.retryCount} '
                '${op.describe()}',
      },
      reason: 'the queue; $why',
    );

    // The game pools kept, and those the sender asked to read again.
    expect(
      {
        for (final row in await db.select(db.householdGamePoolReadsTable).get())
          if (row.userId == kUserId) row.householdId,
      },
      {
        for (final MapEntry(key: householdId, value: kept) in gamePools.entries)
          if (kept) householdId,
      },
      reason: 'game pools; $why',
    );
    expect(gamePool.asked, asked, reason: 'game pool reads; $why');

    // Another user's state, untouched.
    expect(await _othersNow(), others, reason: 'another user; $why');

    // The record agrees with itself, by rules that hold whatever got stuck
    // on the way. The last sharing change still outstanding is the one the
    // switch shows, so no roster read flips it back; with none outstanding,
    // none waits.
    for (final MapEntry(key: householdId, value: member) in members.entries) {
      if (!member.present) continue;
      final outstanding = [
        for (final op in ops)
          if (op.kind == _Kind.share &&
              op.household == householdId &&
              !op.completed)
            op,
      ];
      expect(
        member.pending,
        outstanding.lastOrNull?.on,
        reason: 'the record, collection sharing with $householdId; $why',
      );
    }
    // The same for each game. While the last of its ops still outstanding
    // is an exclusion, it is waiting to be excluded, unless its entry is
    // gone from this device, with nothing to build its row from, as the
    // server leaves it out too. While that op is a restore, it is waiting to
    // be put back, which no read lists, or gone.
    // With none outstanding, it is excluded or gone.
    for (final householdId in _kHouseholds) {
      if (!members[householdId]!.present) continue;
      for (final entry in entries.values) {
        final record = [
          for (final op in ops)
            if (op.ofGame &&
                op.household == householdId &&
                identical(op.entry, entry))
              op,
        ];
        if (record.isEmpty) continue;
        final last = record.where((op) => !op.completed).lastOrNull;
        final state = rows[(householdId, entry)]?.state;
        final reason = 'the record, ${entry.id} in $householdId; $why';
        if (last == null) {
          expect(state, isNot(isIn(_waiting)), reason: reason);
        } else if (last.kind == _Kind.exclude) {
          expect(
            state,
            entry.gone
                ? anyOf(isNull, ExcludedGameState.waitingToExclude)
                : ExcludedGameState.waitingToExclude,
            reason: reason,
          );
        } else {
          expect(
            state,
            anyOf(isNull, ExcludedGameState.waitingToRestore),
            reason: reason,
          );
        }
      }
    }
  }
}
