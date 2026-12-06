import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';

/// What a [FriendshipStore] holds at one moment.
@immutable
final class FriendshipSnapshot {
  const FriendshipSnapshot({
    this.rows,
    this.reading = false,
    this.failed = false,
  });

  /// Every friendship the user is in, in every status, as the last full read
  /// found them and the actions since left them. Null until the first full
  /// read lands.
  final List<Friendship>? rows;

  /// A full read is out.
  final bool reading;

  /// The latest full read to finish failed. A retry leaves it set while it
  /// is out, and clears it when it lands.
  final bool failed;

  @override
  bool operator ==(Object other) =>
      other is FriendshipSnapshot &&
      other.reading == reading &&
      other.failed == failed &&
      listEquals(other.rows, rows);

  @override
  int get hashCode => Object.hash(
    rows == null ? null : Object.hashAll(rows!),
    reading,
    failed,
  );

  @override
  String toString() =>
      'FriendshipSnapshot(rows: '
      '${rows?.map((row) => '${row.id}:${row.status.name}').toList()}, '
      'reading: $reading, failed: $failed)';
}

/// One in-memory list of every friendship the signed-in user is in, in every
/// status, for one user session (#1212). Every screen reads it and acts
/// through it, so an action taken on one shows on the others. Nothing is
/// stored on the device.
///
/// ## Reading
///
/// [refresh] reads every page of the list and replaces [FriendshipSnapshot]
/// `rows` with all of them at once. A call while a read is out joins it. A
/// read that fails keeps the rows there were and sets `failed`; a refused
/// read is a failed read too, since the list was never what was refused.
///
/// ## Actions
///
/// Each action sends one request and answers with a [FriendActionResult].
/// One that the server takes puts the row it answers with into the list, or
/// for [remove] drops the row, and emits. A refusal is read from its status
/// (#1212):
///
/// - 400 or 409: the friendship isn't where the screen thought. The list is
///   read again, and [FriendActionRefused.now] is the pair's row as it is.
///   If that read fails, `now` is null: the row the list still holds is the
///   one the server refused, and says nothing of how it stands.
/// - 403 on [send]: they aren't taking friend requests. Nothing is read
///   again.
/// - 403 on any other action: the row moved under the screen, as when the
///   other person blocked the user, which makes the blocker its requester,
///   or deleted it while the action was out. The server refuses that as not
///   the user's to change, so it reads as changed, as a 400 does.
/// - 404: they, or the friendship, are gone. The list is read again, so the
///   row goes too.
///
/// An answer the client can't read, a [FriendshipPermanentException], is a
/// [FriendActionUnclear]: the server was reached, and with a 2xx whose body
/// can't be read it may have taken the action, so the list is read again.
/// Anything else is a [FriendActionFailed].
///
/// ## A read that an answer overtakes (#1213)
///
/// A read that started before an action's answer arrived may have been
/// answered before the server took the action, and applying it would undo
/// what the screen just showed: a friend request sent, then *Add friend*
/// again. So such a read is thrown away and made again, and whoever is
/// waiting on [refresh] waits for the read that replaces it. A refusal that
/// reads the list again counts as such an answer too, so that the read it
/// waits for started after the server said no.
///
/// ## A read the list changes under (#1213)
///
/// The list is newest activity first. A row someone else changes between two
/// pages moves to page 1, already read, and every row above where it was
/// moves down one: the next page repeats a row, and the moved row is never
/// read. A row created or deleted between two pages moves the rows below it
/// down or up one, and changes the total; a deletion skips the row at the
/// page boundary. Either way the read is torn, and landing it
/// would drop a row: *Add friend* offered to a friend. So a repeated row, or
/// a total that changes between pages, throws the read away and reads again
/// from page 1. Three torn passes in one read are a failed read.
///
/// ## Disposal
///
/// [dispose] ends the store with the session. Nothing is emitted after it,
/// [changes] is done, every [refresh] and action still out resolves, and
/// nothing more is sent.
class FriendshipStore {
  FriendshipStore({
    required this._remote,
    required this.userId,
    BgeLogger? logger,
  }) : _logger = logger ?? BgeLogger('bge.friends.store');

  /// How many torn passes one read makes before it gives up.
  static const int _tornReadTries = 3;

  /// The signed-in user whose friendships these are.
  final String userId;

  final FriendshipRemoteDataSource _remote;
  final BgeLogger _logger;
  final StreamController<FriendshipSnapshot> _changes =
      StreamController<FriendshipSnapshot>.broadcast();

  FriendshipSnapshot _current = const FriendshipSnapshot();

  /// The read every [refresh] caller is waiting on, while one is out.
  Completer<void>? _read;

  /// The actions out, so that [dispose] can resolve them.
  final Set<Completer<FriendActionResult>> _acting = {};

  /// Counts the answers a read started before them may predate. A read that
  /// sees it move is thrown away.
  int _answers = 0;

  bool _disposed = false;

  FriendshipSnapshot get current => _current;

  /// Every new snapshot. Broadcast, and done once the store is disposed.
  // Held rather than read off the controller on each call, so every call
  // returns the same stream.
  late final Stream<FriendshipSnapshot> changes = _changes.stream;

  /// Reads the whole list again. Never throws: a failure shows as
  /// [FriendshipSnapshot.failed].
  Future<void> refresh() {
    // A read sent after the session ended could go out as the next user.
    if (_disposed) return Future.value();
    final out = _read;
    if (out != null) return out.future;

    final read = _read = Completer<void>();
    _emit(
      FriendshipSnapshot(
        rows: _current.rows,
        reading: true,
        failed: _current.failed,
      ),
    );
    unawaited(_readUntilCurrent(read));
    return read.future;
  }

  /// The row between the user and [otherUserId] in the current list, in any
  /// status. A pair has one row at most.
  Friendship? between(String otherUserId) {
    for (final row in _current.rows ?? const <Friendship>[]) {
      if (_otherIn(row) == otherUserId) return row;
    }
    return null;
  }

  Future<FriendActionResult> send(String addresseeId) => _act(
    FriendVerb.send,
    () => _remote.sendRequest(addresseeId),
    other: addresseeId,
  );

  Future<FriendActionResult> accept(String friendshipId) => _act(
    FriendVerb.accept,
    () => _remote.accept(friendshipId),
    friendshipId: friendshipId,
  );

  Future<FriendActionResult> decline(String friendshipId) => _act(
    FriendVerb.decline,
    () => _remote.decline(friendshipId),
    friendshipId: friendshipId,
  );

  /// Takes back a pending request. A `PATCH`, never a delete: a delete would
  /// end a friendship the other person had just accepted (#1212).
  Future<FriendActionResult> withdraw(String friendshipId) => _act(
    FriendVerb.withdraw,
    () => _remote.withdraw(friendshipId),
    friendshipId: friendshipId,
  );

  Future<FriendActionResult> remove(String friendshipId) => _act(
    FriendVerb.remove,
    () async {
      await _remote.remove(friendshipId);
      return null;
    },
    friendshipId: friendshipId,
  );

  /// Closes [changes] and resolves everything still out. An answer that
  /// arrives later is dropped, and nothing more is sent.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    final read = _read;
    _read = null;
    if (read != null && !read.isCompleted) read.complete();

    for (final acting in _acting) {
      acting.complete(FriendActionFailed(StateError('The session ended')));
    }
    _acting.clear();

    // Not awaited: a listener that is paused would hold the scope's teardown.
    unawaited(_changes.close());
  }

  /// Reads until a read lands that nothing overtook or tore, then lands it.
  Future<void> _readUntilCurrent(Completer<void> read) async {
    try {
      var torn = 0;
      while (true) {
        final pass = await _readEveryPage();
        if (_disposed) return;
        switch (pass) {
          case _Whole(:final rows):
            _read = null;
            _emit(FriendshipSnapshot(rows: rows));
            return;
          case _Overtaken():
            continue;
          case _Torn():
            if (++torn < _tornReadTries) continue;
            // A list that keeps changing under the read is ruled a failed
            // read, not landed with a row it knows may be missing.
            _logger.info(
              'The friendships kept changing while they were read; keeping '
              'the last list',
              context: {'tries': torn},
            );
            _readFailed();
            return;
        }
      }
    } on Object catch (error, stackTrace) {
      if (_disposed) return;
      if (error is FriendshipRemoteException) {
        _logger.info(
          'Could not read the friendships; keeping the last list',
          error: error,
          stackTrace: stackTrace,
        );
      } else {
        // Unreachable by contract: the remote wraps every failure. Caught all
        // the same, because nobody awaits this read itself.
        _logger.warn(
          'Reading the friendships failed unexpectedly; keeping the last list',
          error: error,
          stackTrace: stackTrace,
        );
      }
      _readFailed();
    } finally {
      if (!read.isCompleted) read.complete();
    }
  }

  /// Ends the read out as failed, keeping the rows there were.
  void _readFailed() {
    _read = null;
    _emit(FriendshipSnapshot(rows: _current.rows, failed: true));
  }

  /// One pass over every page, from page 1.
  Future<_Pass> _readEveryPage() async {
    final since = _answers;
    final rows = <Friendship>[];
    final seen = <String>{};
    int? total;

    // The default limit is the server's ceiling, the fewest pages.
    for (var page = 1; ; page++) {
      final PaginatedResult<Friendship> answer;
      try {
        answer = await _remote.fetchFriendships(page: page);
      } on Object {
        // An overtaken read is made again even when it failed: whoever
        // waits on it is owed a read that started after the answer.
        if (_disposed || _answers != since) return const _Overtaken();
        rethrow;
      }
      // After dispose too: the caller checks for that first.
      if (_disposed || _answers != since) return const _Overtaken();

      // A repeated row or a new total: the list changed between two pages.
      final meta = answer.meta;
      total ??= meta.total;
      if (meta.total != total) return const _Torn();
      for (final row in answer.items) {
        if (!seen.add(row.id)) return const _Torn();
        rows.add(row);
      }

      if (!meta.hasMore) return _Whole(List.unmodifiable(rows));
      // More past the last page of a total that held still is torn too. The
      // API never sends it, since its hasMore is page < totalPages, but it
      // bounds the pass for a server that never says the list has ended.
      if (page >= meta.totalPages) return const _Torn();
    }
  }

  Future<FriendActionResult> _act(
    FriendVerb verb,
    Future<Friendship?> Function() send, {
    String? friendshipId,
    String? other,
  }) {
    if (_disposed) {
      return Future.value(
        FriendActionFailed(StateError('The session ended')),
      );
    }

    final known = _withId(friendshipId);
    final acting = Completer<FriendActionResult>();
    _acting.add(acting);
    unawaited(
      _answer(
        verb,
        send,
        friendshipId: friendshipId,
        other: other ?? (known == null ? null : _otherIn(known)),
      ).then((result) {
        _acting.remove(acting);
        if (!acting.isCompleted) acting.complete(result);
      }),
    );
    return acting.future;
  }

  /// Sends one action and reads its answer. Never throws.
  Future<FriendActionResult> _answer(
    FriendVerb verb,
    Future<Friendship?> Function() send, {
    required String? friendshipId,
    required String? other,
  }) async {
    try {
      final row = await send();
      _land(row, friendshipId: friendshipId);
      return const FriendActionDone();
    } on FriendshipRefusedException catch (error) {
      final reason = switch (error.statusCode) {
        400 || 409 => FriendRefusal.changed,
        403 when verb == FriendVerb.send => FriendRefusal.notTaking,
        // Only the row's own participant may act on it, so a 403 here means
        // the row moved: a block made the other person its requester, or a
        // delete took it while this was out.
        403 => FriendRefusal.changed,
        404 => FriendRefusal.gone,
        _ => null,
      };
      _logger.info(
        'The server refused a friendship action',
        context: {'verb': verb.name, 'statusCode': error.statusCode},
      );
      if (reason == null) return FriendActionFailed(error);
      if (reason == FriendRefusal.notTaking) {
        return const FriendActionRefused(FriendRefusal.notTaking);
      }

      await _readAfterAnswer();
      // A read that failed left the list as it was, so its row is the one
      // the server refused.
      final reread = !_current.failed;
      return FriendActionRefused(
        reason,
        now: reason == FriendRefusal.changed && reread
            ? (other == null ? _withId(friendshipId) : between(other))
            : null,
      );
    } on FriendshipPermanentException catch (error, stackTrace) {
      _logger.warn(
        'The server answered a friendship action in a way this app cannot '
        'read',
        error: error,
        stackTrace: stackTrace,
        context: {'verb': verb.name, 'statusCode': error.statusCode},
      );
      // With a 2xx the server may have taken the action, so the list, not
      // this answer, says where things stand.
      await _readAfterAnswer();
      return FriendActionUnclear(error);
    } on Object catch (error, stackTrace) {
      // A FriendshipRemoteException, or unreachable by contract. Caught all
      // the same, since a screen waits on this to free the row it disabled.
      _logger.info(
        'A friendship action failed',
        error: error,
        stackTrace: stackTrace,
        context: {'verb': verb.name},
      );
      return FriendActionFailed(error);
    }
  }

  /// Reads the list again after an answer that says it is stale. A read
  /// already out may predate whatever the server answered, so it counts as
  /// overtaken and is made again.
  Future<void> _readAfterAnswer() {
    _answers++;
    return refresh();
  }

  /// Puts an action's answer into the list: [row] in place of the pair's
  /// row, or with no row, the row [friendshipId] dropped.
  void _land(Friendship? row, {required String? friendshipId}) {
    if (_disposed) return;
    _answers++;

    // Before the first full read lands there is no list to put it in. A read
    // out is overtaken and made again, and finds the row there; with none
    // out, as after the first read failed, one is started.
    final rows = _current.rows;
    if (rows == null) {
      unawaited(refresh());
      return;
    }

    final other = row == null ? null : _otherIn(row);
    _emit(
      FriendshipSnapshot(
        rows: List.unmodifiable([
          ?row,
          for (final kept in rows)
            if (kept.id != friendshipId && _otherIn(kept) != other) kept,
        ]),
        reading: _current.reading,
        failed: _current.failed,
      ),
    );
  }

  Friendship? _withId(String? friendshipId) {
    for (final row in _current.rows ?? const <Friendship>[]) {
      if (row.id == friendshipId) return row;
    }
    return null;
  }

  String _otherIn(Friendship row) => row.otherThan(userId).id;

  void _emit(FriendshipSnapshot next) {
    if (_disposed) return;
    _current = next;
    _changes.add(next);
  }
}

/// What one pass over the pages found.
sealed class _Pass {
  const _Pass();
}

/// Every page, with nothing changed under them.
final class _Whole extends _Pass {
  const _Whole(this.rows);

  final List<Friendship> rows;
}

/// An answer arrived while the pages were out, which they may predate.
final class _Overtaken extends _Pass {
  const _Overtaken();
}

/// The list changed between two pages, so a row may never have been read.
final class _Torn extends _Pass {
  const _Torn();
}
