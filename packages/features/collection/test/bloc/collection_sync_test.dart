import 'package:flutter_test/flutter_test.dart';
import 'package:game_collection/game_collection.dart';
import 'package:interfaces/sync.dart';

void main() {
  group('CollectionSync.of', () {
    test('a delivered send is synced', () {
      expect(CollectionSync.of(const SyncDelivered()), CollectionSync.synced);
    });

    test('a parked send is refused', () {
      expect(
        CollectionSync.of(const SyncParked('400')),
        CollectionSync.refused,
      );
    });

    test('a send that was not claimed or failed stays queued', () {
      expect(CollectionSync.of(const SyncNotClaimed()), CollectionSync.queued);
      expect(
        CollectionSync.of(const SyncFailed(SyncFailure.unreachable, 'offline')),
        CollectionSync.queued,
      );
    });
  });

  group('CollectionSync.worstOf', () {
    const delivered = SyncDelivered();
    const waiting = SyncNotClaimed();
    const refused = SyncParked('400');

    for (final (deliveries, worst) in <(List<SyncDelivery>, CollectionSync)>[
      ([delivered], CollectionSync.synced),
      ([delivered, delivered], CollectionSync.synced),
      ([waiting, delivered], CollectionSync.queued),
      ([delivered, waiting], CollectionSync.queued),
      ([refused, waiting], CollectionSync.refused),
      ([waiting, refused], CollectionSync.refused),
      ([delivered, refused, delivered], CollectionSync.refused),
    ]) {
      test('of ${deliveries.map((d) => d.runtimeType).join(', ')} is '
          '${worst.name}', () {
        expect(CollectionSync.worstOf(deliveries), worst);
      });
    }
  });
}
