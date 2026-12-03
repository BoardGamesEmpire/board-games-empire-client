import 'dart:async';

import 'package:app_shell/app_shell.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _MockAppBootstrapCubit extends MockCubit<AppBootstrapState>
    implements AppBootstrapCubit {}

/// A marker the collection-list builder returns, so the test can tell the
/// builder's screen from the [NotYetAvailableScreen] fallback.
const _listMarkerKey = Key('collection_list_route_marker');
const _entryMarkerKey = Key('collection_entry_route_marker');
const _copyMarkerKey = Key('collection_copy_route_marker');
const _ratingsMarkerKey = Key('collection_ratings_route_marker');

void main() {
  late _MockAppBootstrapCubit cubit;

  setUp(() => cubit = _MockAppBootstrapCubit());

  Future<GoRouter> pumpRouter(
    WidgetTester tester, {
    CollectionListScreenBuilder? collectionListBuilder,
    CollectionEntryScreenBuilder? collectionEntryBuilder,
    CollectionCopyScreenBuilder? collectionCopyBuilder,
    CollectionRatingsScreenBuilder? collectionRatingsBuilder,
  }) async {
    whenListen(
      cubit,
      const Stream<AppBootstrapState>.empty(),
      initialState: const AppBootstrapReady(),
    );
    final listenable = BootstrapStreamListenable(cubit.stream);
    final router = buildAppRouter(
      bootstrapCubit: cubit,
      refreshListenable: listenable,
      collectionListBuilder: collectionListBuilder,
      collectionEntryBuilder: collectionEntryBuilder,
      collectionCopyBuilder: collectionCopyBuilder,
      collectionRatingsBuilder: collectionRatingsBuilder,
    );
    addTearDown(() {
      router.dispose();
      listenable.dispose();
    });
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: ShellLocalizations.localizationsDelegates,
        supportedLocales: ShellLocalizations.supportedLocales,
      ),
    );
    await tester.pump();
    return router;
  }

  group('buildAppRouter — collection-list route (#44)', () {
    testWidgets('resolves the collection-list builder when supplied', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        collectionListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
      );

      router.go(AppRoutes.collection);
      await tester.pumpAndSettle();

      // Also proves a ready app is not bounced off it: it is not a
      // bootstrap location.
      expect(find.byKey(_listMarkerKey), findsOneWidget);
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(tester);

      router.go(AppRoutes.collection);
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });

  group('buildAppRouter — collection-entry route (#46)', () {
    testWidgets('builds the entry over the list, with the id', (tester) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        collectionListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
        collectionEntryBuilder: (_, id) {
          seen = id;
          return const Scaffold(body: SizedBox(key: _entryMarkerKey));
        },
      );

      router.go(AppRoutes.collectionEntryOf('gc-1'));
      await tester.pumpAndSettle();

      expect(seen, 'gc-1');
      expect(find.byKey(_entryMarkerKey), findsOneWidget);
      // A go straight to the entry still builds the list beneath it.
      expect(find.byKey(_listMarkerKey, skipOffstage: false), findsOneWidget);
    });

    testWidgets('an id that needs encoding round-trips', (tester) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        collectionEntryBuilder: (_, id) {
          seen = id;
          return const Scaffold(body: SizedBox(key: _entryMarkerKey));
        },
      );

      router.go(AppRoutes.collectionEntryOf('a b/c?d'));
      await tester.pumpAndSettle();

      expect(seen, 'a b/c?d');
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(tester);

      router.go(AppRoutes.collectionEntryOf('gc-1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });

  group('buildAppRouter — collection-copy route (#1134)', () {
    testWidgets('builds the copy over its entry, with both ids', (
      tester,
    ) async {
      (String, String)? seen;
      final router = await pumpRouter(
        tester,
        collectionListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
        collectionEntryBuilder: (_, id) =>
            Scaffold(body: Text('entry $id', key: _entryMarkerKey)),
        collectionCopyBuilder: (_, entryId, copyId, {extra}) {
          seen = (entryId, copyId);
          return const Scaffold(body: SizedBox(key: _copyMarkerKey));
        },
      );

      router.go(AppRoutes.collectionCopyOf('gc-1', 'c-1'));
      await tester.pumpAndSettle();

      expect(seen, ('gc-1', 'c-1'));
      expect(find.byKey(_copyMarkerKey), findsOneWidget);
      // A go straight to the copy still builds its entry beneath it, and the
      // list beneath that.
      expect(find.text('entry gc-1', skipOffstage: false), findsOneWidget);
      expect(find.byKey(_listMarkerKey, skipOffstage: false), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_copyMarkerKey), findsNothing);
      expect(find.byKey(_entryMarkerKey), findsOneWidget);
    });

    testWidgets('ids that need encoding round-trip', (tester) async {
      (String, String)? seen;
      final router = await pumpRouter(
        tester,
        collectionCopyBuilder: (_, entryId, copyId, {extra}) {
          seen = (entryId, copyId);
          return const Scaffold(body: SizedBox(key: _copyMarkerKey));
        },
      );

      router.go(AppRoutes.collectionCopyOf('a b/c?d', 'e/f#g'));
      await tester.pumpAndSettle();

      expect(seen, ('a b/c?d', 'e/f#g'));
    });

    testWidgets("hands the builder what the push carried, and a go's none", (
      tester,
    ) async {
      final seen = <Object?>[];
      final router = await pumpRouter(
        tester,
        collectionEntryBuilder: (_, id) => const Scaffold(),
        collectionCopyBuilder: (_, entryId, copyId, {extra}) {
          seen.add(extra);
          return const Scaffold(body: SizedBox(key: _copyMarkerKey));
        },
      );

      router.go(AppRoutes.collectionEntryOf('gc-1'));
      await tester.pumpAndSettle();
      unawaited(
        router.push<void>(
          AppRoutes.collectionCopyOf('gc-1', 'c-1'),
          extra: 'the copy as read',
        ),
      );
      await tester.pumpAndSettle();
      expect(seen.last, 'the copy as read');

      router.go(AppRoutes.collectionCopyOf('gc-1', 'c-2'));
      await tester.pumpAndSettle();
      expect(seen.last, isNull);
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(tester);

      router.go(AppRoutes.collectionCopyOf('gc-1', 'c-1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });

  group('buildAppRouter — collection-ratings route (#1134)', () {
    testWidgets('builds the rating history over its entry, with its id', (
      tester,
    ) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        collectionListBuilder: (_) =>
            const Scaffold(body: SizedBox(key: _listMarkerKey)),
        collectionEntryBuilder: (_, id) =>
            Scaffold(body: Text('entry $id', key: _entryMarkerKey)),
        collectionRatingsBuilder: (_, entryId) {
          seen = entryId;
          return const Scaffold(body: SizedBox(key: _ratingsMarkerKey));
        },
      );

      router.go(AppRoutes.collectionRatingsOf('gc-1'));
      await tester.pumpAndSettle();

      expect(seen, 'gc-1');
      expect(find.byKey(_ratingsMarkerKey), findsOneWidget);
      // A go straight to it still builds its entry beneath it, and the list
      // beneath that.
      expect(find.text('entry gc-1', skipOffstage: false), findsOneWidget);
      expect(find.byKey(_listMarkerKey, skipOffstage: false), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(_ratingsMarkerKey), findsNothing);
      expect(find.byKey(_entryMarkerKey), findsOneWidget);
    });

    testWidgets('an id that needs encoding round-trips', (tester) async {
      String? seen;
      final router = await pumpRouter(
        tester,
        collectionRatingsBuilder: (_, entryId) {
          seen = entryId;
          return const Scaffold(body: SizedBox(key: _ratingsMarkerKey));
        },
      );

      router.go(AppRoutes.collectionRatingsOf('a b/c?d'));
      await tester.pumpAndSettle();

      expect(seen, 'a b/c?d');
    });

    testWidgets('a copy and the rating history are told apart', (
      tester,
    ) async {
      final router = await pumpRouter(
        tester,
        collectionCopyBuilder: (_, entryId, copyId, {extra}) =>
            const Scaffold(body: SizedBox(key: _copyMarkerKey)),
        collectionRatingsBuilder: (_, entryId) =>
            const Scaffold(body: SizedBox(key: _ratingsMarkerKey)),
      );

      router.go(AppRoutes.collectionCopyOf('gc-1', 'ratings'));
      await tester.pumpAndSettle();
      expect(find.byKey(_copyMarkerKey), findsOneWidget);

      router.go(AppRoutes.collectionRatingsOf('gc-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(_ratingsMarkerKey), findsOneWidget);
    });

    testWidgets('falls back to NotYetAvailable when no builder is supplied', (
      tester,
    ) async {
      final router = await pumpRouter(tester);

      router.go(AppRoutes.collectionRatingsOf('gc-1'));
      await tester.pumpAndSettle();

      expect(find.byType(NotYetAvailableScreen), findsOneWidget);
    });
  });
}
