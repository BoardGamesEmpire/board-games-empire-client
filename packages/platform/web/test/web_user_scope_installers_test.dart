// The list is platform-neutral by construction — every entry comes from a
// package that compiles for the VM — which is exactly why its membership can
// be asserted here rather than only in a browser suite (#137).
@TestOn('vm')
library;

import 'package:access/access.dart';
import 'package:di/di.dart';
import 'package:dio_network/dio_network.dart';
import 'package:drift_storage/drift_storage.dart';
import 'package:events/events.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:friends/friends.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_collection/game_collection.dart';
import 'package:household/household.dart';
import 'package:models/domain.dart';
import 'package:sync_queue/sync_queue.dart';
import 'package:web_network/web_network.dart' show SessionRemotesInstaller;
import 'package:web_platform/web.dart';

void main() {
  group('buildWebUserScopeInstallers', () {
    test('installs the shared user-session tier, re-hydrate seam first', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      // Order is structural: the re-hydrate registry has to exist before any
      // hydrating installer can register itself with it (#302), and each
      // hydrate installer resolves a repository the tier above it registers.
      expect(installers, hasLength(13));
      expect(installers[0], isA<SessionRehydratorInstaller>());
      expect(installers[1], isA<SessionRemotesInstaller>());
      expect(installers[2], isA<RealtimeInstaller>());
      expect(installers[3], isA<UserSessionScopeInstaller>());
      expect(installers[4], isA<HouseholdHydrateInstaller>());
      expect(installers[5], isA<GameCollectionHydrateInstaller>());
      expect(installers[6], isA<EventHydrateInstaller>());
      expect(installers[7], isA<CallerAccessInstaller>());
      expect(installers[8], isA<DataGatewaySearchGrantInstaller>());
      expect(installers[9], isA<FriendshipStoreInstaller>());
      expect(installers[10], isA<SyncSenderInstaller>());
      expect(installers[11], isA<SyncQueueDrainInstaller>());
      expect(installers[12], isA<PersistentStorageRequestInstaller>());
    });

    test('runs SessionRemotesInstaller before every installer that resolves a '
        'remote (#587)', () {
      // An installer keeps the remote it resolves for the session's life: a
      // hydrate, the access read, the sync sender. Each has to find the
      // session's own, which asks whose session it is (#587), and not fall
      // through to the server's, which sends nothing.
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      final remotes = installers.indexWhere(
        (i) => i is SessionRemotesInstaller,
      );

      expect(installers.whereType<SessionRemotesInstaller>(), hasLength(1));
      expect(remotes, isNonNegative);
      for (final resolver in [
        installers.indexWhere((i) => i is HouseholdHydrateInstaller),
        installers.indexWhere((i) => i is GameCollectionHydrateInstaller),
        installers.indexWhere((i) => i is EventHydrateInstaller),
        installers.indexWhere((i) => i is CallerAccessInstaller),
        installers.indexWhere((i) => i is FriendshipStoreInstaller),
        installers.indexWhere((i) => i is SyncSenderInstaller),
      ]) {
        expect(resolver, greaterThan(remotes));
      }
    });

    test('has one RealtimeInstaller, after the rehydrator, so the session owns '
        'its socket (#473)', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      expect(installers.whereType<RealtimeInstaller>(), hasLength(1));
      expect(
        installers.indexWhere((i) => i is RealtimeInstaller),
        greaterThan(
          installers.indexWhere((i) => i is SessionRehydratorInstaller),
        ),
      );
    });

    test('has one DataGatewaySearchGrantInstaller, so a refusal ends with '
        'the session (#795)', () {
      expect(
        buildWebUserScopeInstallers(requestPersistentStorage: () async {})
            .whereType<DataGatewaySearchGrantInstaller>(),
        hasLength(1),
      );
    });

    test('has one FriendshipStoreInstaller, after the session remotes it '
        'resolves (#1213)', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      expect(installers.whereType<FriendshipStoreInstaller>(), hasLength(1));
      expect(
        installers.indexWhere((i) => i is FriendshipStoreInstaller),
        greaterThan(installers.indexWhere((i) => i is SessionRemotesInstaller)),
      );
    });

    test('has one CallerAccessInstaller, after the rehydrator, asking for the '
        'game, DataGateway, household and settings types (#456, #684, #807, '
        '#713)', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      final callerAccess = installers.whereType<CallerAccessInstaller>();

      expect(callerAccess, hasLength(1));
      expect(
        installers.indexWhere((i) => i is CallerAccessInstaller),
        greaterThan(
          installers.indexWhere((i) => i is SessionRehydratorInstaller),
        ),
      );
      expect(callerAccess.single.resourceTypes, {
        ResourceType.dataGateway,
        ResourceType.game,
        ResourceType.household,
        ResourceType.systemSetting,
      });
    });

    test('holds the sender and the drain over it, drain last (#447)', () {
      // The create screen sends through the sender on both platforms, and the
      // drain over it sends what an inline send could not. On web the drain
      // runs each pass under the Web Lock the server scope registers, so it
      // composes after the sender it wraps.
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      expect(installers.whereType<SyncSenderInstaller>(), hasLength(1));
      expect(installers.whereType<SyncQueueDrainInstaller>(), hasLength(1));
      expect(
        installers.indexWhere((i) => i is SyncQueueDrainInstaller),
        greaterThan(installers.indexWhere((i) => i is SyncSenderInstaller)),
      );
    });

    test('runs the same installer native does, not a web copy of it', () {
      // The #244 property worth pinning: `UserSessionScopeInstaller` is the
      // platform-neutral one from `drift_storage`, so the sync queue,
      // household and collection repositories are wired identically on both
      // platforms. A web-specific reimplementation is the divergence this
      // epic exists to close.
      expect(
        buildWebUserScopeInstallers(requestPersistentStorage: () async {})
            .whereType<UserSessionScopeInstaller>(),
        hasLength(1),
      );
    });

    test('runs the same hydrate installer native does, not a web copy '
        '(#125)', () {
      // The other half of the property above. `HouseholdHydrateInstaller`
      // moved out of `native_platform` into the household feature so both
      // lists could hold it; a `WebHouseholdHydrateInstaller` beside it would
      // be two copies of the #269 status window, the #302 re-hydrate
      // registration and the #300 staleness closure, free to drift apart.
      expect(
        buildWebUserScopeInstallers(requestPersistentStorage: () async {})
            .whereType<HouseholdHydrateInstaller>(),
        hasLength(1),
      );
    });

    test('the hydrate installer runs after the tier registering the '
        'repository it resolves', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      final storage = installers.indexWhere(
        (i) => i is UserSessionScopeInstaller,
      );
      final hydrate = installers.indexWhere(
        (i) => i is HouseholdHydrateInstaller,
      );

      // Native's equivalent is
      // `native_platform/test/household_hydrate_installer_ordering_test.dart`.
      expect(storage, isNonNegative);
      expect(hydrate, greaterThan(storage));
    });

    test('runs the same collection hydrate installer native does, after the '
        'tiers it depends on (#259)', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      final rehydrator = installers.indexWhere(
        (i) => i is SessionRehydratorInstaller,
      );
      final storage = installers.indexWhere(
        (i) => i is UserSessionScopeInstaller,
      );
      final hydrate = installers.indexWhere(
        (i) => i is GameCollectionHydrateInstaller,
      );

      expect(
        installers.whereType<GameCollectionHydrateInstaller>(),
        hasLength(1),
      );
      expect(hydrate, greaterThan(storage));
      expect(hydrate, greaterThan(rehydrator));
    });

    test('runs the same event hydrate installer native does, after the tiers '
        'it depends on (#496)', () {
      final installers = buildWebUserScopeInstallers(
        requestPersistentStorage: () async {},
      );

      final rehydrator = installers.indexWhere(
        (i) => i is SessionRehydratorInstaller,
      );
      final storage = installers.indexWhere(
        (i) => i is UserSessionScopeInstaller,
      );
      final hydrate = installers.indexWhere((i) => i is EventHydrateInstaller);

      // Native's equivalent is
      // `native_platform/test/event_hydrate_installer_ordering_test.dart`.
      expect(installers.whereType<EventHydrateInstaller>(), hasLength(1));
      expect(hydrate, greaterThan(storage));
      expect(hydrate, greaterThan(rehydrator));
    });
  });
}
