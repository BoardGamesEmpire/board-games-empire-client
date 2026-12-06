import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:test/test.dart';

void main() {
  group('EventInviteDraft', () {
    test('defaults to offering Participant, with no message', () {
      final draft = EventInviteDraft(userId: 'u1');

      expect(draft.role, EventRole.participant);
      expect(draft.message, isNull);
    });

    test('refuses an empty user id', () {
      expect(() => EventInviteDraft(userId: ''), throwsArgumentError);
    });

    test('refuses host', () {
      expect(
        () => EventInviteDraft(userId: 'u1', role: EventRole.host),
        throwsArgumentError,
      );
    });

    test('refuses unknown, which has no wire name', () {
      expect(
        () => EventInviteDraft(userId: 'u1', role: EventRole.unknown),
        throwsArgumentError,
      );
    });

    test('accepts every other role', () {
      for (final role in EventRole.values) {
        if (role == EventRole.host || role == EventRole.unknown) continue;
        expect(EventInviteDraft(userId: 'u1', role: role).role, role);
      }
    });

    test('trims the message, and stores an empty one as null', () {
      expect(
        EventInviteDraft(userId: 'u1', message: ' Come play \n').message,
        'Come play',
      );
      expect(EventInviteDraft(userId: 'u1', message: '\n\t ').message, isNull);
    });

    test('accepts a 1000-character message and refuses a 1001-character '
        'one', () {
      expect(
        EventInviteDraft(userId: 'u1', message: 'a' * 1000).message,
        hasLength(1000),
      );
      expect(
        () => EventInviteDraft(userId: 'u1', message: 'a' * 1001),
        throwsArgumentError,
      );
    });

    test('counts the length the server does: trimmed, and one per emoji', () {
      // 1001 characters before trimming, 1000 after.
      expect(
        EventInviteDraft(userId: 'u1', message: ' ${'a' * 1000}').message,
        hasLength(1000),
      );
      // 1000 emoji are 2000 Dart code units and 1000 to the server.
      final emoji = '\u{1F3B2}' * 1000;
      expect(EventInviteDraft(userId: 'u1', message: emoji).message, emoji);
      expect(
        () => EventInviteDraft(userId: 'u1', message: '$emoji\u{1F3B2}'),
        throwsArgumentError,
      );
    });
  });
}
