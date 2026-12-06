import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:friends/src/widgets/friend_outcome_message.dart';
import 'package:models/domain.dart';

import '../support/fake_friendship_remote.dart';

void main() {
  final l10n = lookupFriendsLocalizations(const Locale('en'));
  const alice = UserSummary(
    id: 'u_alice',
    username: 'alice',
    displayName: 'Alice Smith',
  );
  const bob = UserSummary(id: 'u_bob', username: 'bob');

  String say(
    FriendVerb verb,
    FriendActionResult result, {
    UserSummary person = alice,
  }) => friendOutcomeMessage(
    l10n,
    verb: verb,
    result: result,
    me: me,
    person: person,
  );

  /// The row between [me] and Alice, as a re-read found it.
  Friendship row(FriendshipStatus status, {bool iAsked = true}) => friendship(
    'f_1',
    requester: iAsked ? me : alice.id,
    addressee: iAsked ? alice.id : me,
    status: status,
  );

  group('done', () {
    test('says what each action did, by the name shown', () {
      const done = FriendActionDone();
      expect(say(FriendVerb.send, done), 'Friend request sent to Alice Smith.');
      expect(
        say(FriendVerb.accept, done),
        'You and Alice Smith are now friends.',
      );
      expect(
        say(FriendVerb.decline, done),
        "Declined Alice Smith's friend request.",
      );
      expect(
        say(FriendVerb.withdraw, done),
        'Withdrew your friend request to Alice Smith.',
      );
      expect(
        say(FriendVerb.remove, done),
        'Removed Alice Smith from your friends.',
      );
    });

    test('names someone with no display name by username', () {
      expect(
        say(FriendVerb.remove, const FriendActionDone(), person: bob),
        'Removed bob from your friends.',
      );
    });
  });

  group('changed', () {
    const generic = "That changed meanwhile. Here's how it stands now.";

    test('says where things stand now', () {
      expect(
        say(
          FriendVerb.withdraw,
          FriendActionRefused(
            FriendRefusal.changed,
            now: row(FriendshipStatus.accepted),
          ),
        ),
        "You're already friends with Alice Smith.",
      );
      expect(
        say(
          FriendVerb.send,
          FriendActionRefused(
            FriendRefusal.changed,
            now: row(FriendshipStatus.pending),
          ),
        ),
        'Your friend request to Alice Smith is already waiting.',
      );
      expect(
        say(
          FriendVerb.send,
          FriendActionRefused(
            FriendRefusal.changed,
            now: row(FriendshipStatus.pending, iAsked: false),
          ),
        ),
        'Alice Smith has already sent you a friend request.',
      );
    });

    test('says only that it changed with no row, none between you, or a '
        'block', () {
      for (final now in [
        null,
        row(FriendshipStatus.declined),
        row(FriendshipStatus.withdrawn),
        row(FriendshipStatus.blocked),
      ]) {
        expect(
          say(
            FriendVerb.accept,
            FriendActionRefused(FriendRefusal.changed, now: now),
          ),
          generic,
          reason: '$now',
        );
      }
    });

    // A row that still stands where the action expected it says nothing
    // new: the server refused for a reason the row doesn't show.
    test('says only that it changed where the row still stands as the '
        'action expected', () {
      expect(
        say(
          FriendVerb.withdraw,
          FriendActionRefused(
            FriendRefusal.changed,
            now: row(FriendshipStatus.pending),
          ),
        ),
        generic,
      );
      for (final verb in [FriendVerb.accept, FriendVerb.decline]) {
        expect(
          say(
            verb,
            FriendActionRefused(
              FriendRefusal.changed,
              now: row(FriendshipStatus.pending, iAsked: false),
            ),
          ),
          generic,
          reason: '$verb',
        );
      }
      expect(
        say(
          FriendVerb.remove,
          FriendActionRefused(
            FriendRefusal.changed,
            now: row(FriendshipStatus.accepted),
          ),
        ),
        generic,
      );
    });
  });

  test('says they are not taking requests, and that they are gone', () {
    expect(
      say(
        FriendVerb.send,
        const FriendActionRefused(FriendRefusal.notTaking),
      ),
      "Alice Smith isn't taking friend requests.",
    );
    expect(
      say(FriendVerb.send, const FriendActionRefused(FriendRefusal.gone)),
      'Alice Smith is no longer on this server.',
    );
  });

  // Only sending names a person to the server. Every other action names a
  // friendship, and a 404 there means the row is gone, as after the other
  // person removed it, not the person (#1212).
  test('says only that it changed when a friendship, not a person, is '
      'gone', () {
    for (final verb in [
      FriendVerb.accept,
      FriendVerb.decline,
      FriendVerb.withdraw,
      FriendVerb.remove,
    ]) {
      expect(
        say(verb, const FriendActionRefused(FriendRefusal.gone)),
        "That changed meanwhile. Here's how it stands now.",
        reason: '$verb',
      );
    }
  });

  test('a failure says to try again', () {
    expect(
      say(FriendVerb.remove, FriendActionFailed(StateError('down'))),
      "Couldn't reach the server. Try again in a minute.",
    );
  });

  // The server was reached, and may have done it.
  test('an answer it cannot read sends them to the list, not the '
      'connection', () {
    for (final verb in FriendVerb.values) {
      expect(
        say(verb, FriendActionUnclear(StateError('unknown status'))),
        'Something went wrong. Check the list before trying again.',
      );
    }
  });
}
