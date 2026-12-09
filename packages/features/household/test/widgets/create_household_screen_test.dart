import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:ui_tokens/ui_tokens.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockSyncOperationSender extends Mock implements SyncOperationSender {}

Household _household({String id = 'hh_local', bool localOnly = true}) =>
    Household(
      id: id,
      name: 'HQ',
      isDirty: localOnly,
      isLocalOnly: localOnly,
      createdAt: DateTime.utc(2024, 1, 15),
      updatedAt: DateTime.utc(2024, 1, 15),
    );

/// What the repository hands back for a create: the optimistic row, the
/// entry it queued, and the op as queued.
typedef _Draft = ({
  Household household,
  String syncQueueId,
  CreateHouseholdOperation operation,
});

_Draft _draft() => (
  household: _household(),
  syncQueueId: 'q1',
  operation: const CreateHouseholdOperation(localId: 'hh_local', name: 'HQ'),
);

const _syncedCopy = 'Household created.';
const _queuedCopy =
    "Household created. It'll finish syncing when you're back online.";
const _refusedCopy =
    "The server didn't accept this household. It's saved on this device: "
    'review it from the home screen to try again or discard it.';
const _errorCopy =
    'Something went wrong creating your household. Please try again.';

/// Pins the #40 create-household screen end to end over a mocked repository
/// and sender: the confirmed / still-queued outcomes surface their distinct
/// localized messages and report the right id, a local failure surfaces the
/// localized error and reports nothing, and the in-flight state disables
/// submit.
///
/// Where the created household is *shown* is not this seam's business (#271) —
/// the screen takes an `onCreated` callback and the shell turns it into a route
/// change. `bge_app_household_create_navigation_test.dart` pins that half,
/// because only a real router has a back stack to assert against.
///
/// Finders are deliberately scoped by widget (#132): `createHouseholdTitle`
/// and `createHouseholdSubmit` are the same English string, so a bare
/// `find.text('Create household')` would pass even if the AppBar title or
/// the button disappeared entirely.
void main() {
  late _MockHouseholdRepository repo;
  late _MockSyncOperationSender sender;
  late FakeSessionLease lease;

  setUpAll(
    () => registerFallbackValue(
      const CreateHouseholdOperation(localId: 'x', name: 'x'),
    ),
  );

  setUp(() {
    repo = _MockHouseholdRepository();
    sender = _MockSyncOperationSender();
    lease = FakeSessionLease();

    when(
      () => repo.create(
        name: any(named: 'name'),
        description: any(named: 'description'),
        reach: any(named: 'reach'),
      ),
    ).thenAnswer((_) async => _draft());

    // The inline send delivers it, and the row moves onto the server's id.
    when(() => sender.deliver(any(), any()))
        .thenAnswer((_) async => const SyncDelivered(householdId: 'hh_server'));
  });

  /// Hosts the screen behind a pushed route — the shape of the drawer path,
  /// where a list route sits beneath the form.
  ///
  /// What the test observes is the id handed to [onCreated] and the fact that
  /// the screen does **not** navigate itself (#271): the route change is the
  /// shell's, so at this seam a success is a callback and nothing else.
  // Themed, like every other harness in the #213 sweep. This one was left
  // unthemed while the failure banner sat at the top of the page: with the
  // real typography, the #209 reveal case below had 243dp to travel back up
  // to it, the tap on submit cut that scroll short (#233), and the banner
  // stopped at -227. The banner now sits above the submit (#211), so a tap
  // there has its answer in place and the case passes themed.
  Widget harness({
    required void Function(String) onCreated,
    ThemeData? theme,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => CreateHouseholdScreen(
                repository: repo,
                sender: sender,
                session: lease,
                onCreated: (_, householdId) => onCreated(householdId),
              ),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );

  Future<void> openScreen(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> fillAndSubmit(WidgetTester tester, {String name = 'HQ'}) async {
    await tester.enterText(find.byKey(CreateHouseholdForm.nameFieldKey), name);
    await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
  }

  /// Sets the render surface to a small window. `MediaQueryData.size` is
  /// metadata and constrains nothing, so the viewport the banner has to be
  /// revealed within has to come from the view.
  ///
  /// 400dp tall rather than the checklist's 480: at 200% text scale this form
  /// still *fits* a 480dp viewport, so there is nothing to scroll and #209's
  /// bug cannot arise there. Desktop and browser are first-class targets, so a
  /// window this short is a real one — and it is the shape where the failure
  /// was reported.
  void useNarrowWindow(WidgetTester tester) {
    useViewSize(tester, const Size(320, 400));
  }

  /// The banner's top edge in the page scroll viewport's own space.
  ///
  /// Geometry rather than `findsOneWidget`, which passes for a banner
  /// scrolled clean out of the viewport — the bug in #209 and the reason no
  /// existing assertion here could catch it.
  double bannerTop(WidgetTester tester) =>
      topInViewport(tester, find.byKey(CreateHouseholdScreen.errorBannerKey));

  /// Outcome copy must land on an announcing surface — never as plain body
  /// text, which would render the same words and announce nothing (#40's
  /// "announce on success/failure"). The two outcomes use different surfaces
  /// on purpose (#191):
  ///
  /// Success replaces the route (#271), so its confirmation has to outlive
  /// the screen. That is a [SnackBar], which Flutter wraps in a
  /// `Semantics(container: true, liveRegion: true)` — verified in
  /// `snack_bar.dart`, and the reason nothing here adds a live-region wrapper
  /// of its own. Nesting two would make screen readers stutter.
  Finder inSnackBar(String copy) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(copy));

  /// Failure keeps the user on the screen, so it belongs on the screen: a
  /// [BgeInlineBanner], which announces itself on appearance.
  Finder inErrorBanner(String copy) => find.descendant(
    of: find.byKey(CreateHouseholdScreen.errorBannerKey),
    matching: find.text(copy),
  );

  group('CreateHouseholdScreen', () {
    testWidgets('renders the localized title in the app bar', (tester) async {
      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);

      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Create household'),
        ),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, 'Create household'),
        findsOneWidget,
      );
    });

    testWidgets('a server-confirmed create shows the synced message and hands '
        'the canonical id to onCreated', (tester) async {
      String? created;
      await tester.pumpWidget(harness(onCreated: (id) => created = id));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inSnackBar(_syncedCopy), findsOneWidget);
      expect(created, 'hh_server');
      verify(() => sender.deliver('q1', any())).called(1);
    });

    testWidgets('a failed send shows the queued message and hands the local '
        'id to onCreated (the household still exists)', (tester) async {
      when(() => sender.deliver(any(), any())).thenAnswer(
        (_) async => SyncFailed(SyncFailure.unreachable, Exception('offline')),
      );

      String? created;
      await tester.pumpWidget(harness(onCreated: (id) => created = id));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inSnackBar(_queuedCopy), findsOneWidget);
      expect(inSnackBar(_syncedCopy), findsNothing);
      // The optimistic local id, which is what the shell will put on the
      // route. A reconcile that later remaps it is #306, not this seam.
      expect(created, 'hh_local');
    });

    testWidgets('a refused create says so, rather than promising a sync '
        'that will not come (#190)', (tester) async {
      when(() => sender.deliver(any(), any()))
          .thenAnswer((_) async => SyncParked(Exception('rejected: 400')));

      String? created;
      await tester.pumpWidget(harness(onCreated: (id) => created = id));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inSnackBar(_refusedCopy), findsOneWidget);
      expect(inSnackBar(_queuedCopy), findsNothing);
      expect(created, 'hh_local');
    });

    testWidgets('a local failure surfaces the localized error and never '
        'reports a creation', (tester) async {
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      var created = false;
      await tester.pumpWidget(harness(onCreated: (_) => created = true));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inErrorBanner(_errorCopy), findsOneWidget);
      // Not a SnackBar: the screen stays put, so the error belongs on it.
      expect(find.byType(SnackBar), findsNothing);
      expect(created, isFalse);
      expect(find.byKey(CreateHouseholdForm.submitButtonKey), findsOneWidget);
    });

    testWidgets('the failure message reaches the semantics tree', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();

      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(RegExp('Something went wrong')),
        findsAtLeastNWidgets(1),
      );

      // Dispose inline, not via addTearDown: flutter_test verifies that no
      // SemanticsHandle is outstanding at the end of the test body, which runs
      // before tearDown callbacks.
      handle.dispose();
    });

    testWidgets('the error banner retires as soon as the user edits', (
      tester,
    ) async {
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);
      await fillAndSubmit(tester);
      await tester.pumpAndSettle();
      expect(inErrorBanner(_errorCopy), findsOneWidget);

      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'HQ2',
      );
      await tester.pumpAndSettle();

      // The banner is bound to bloc state, so unlike the SnackBar it
      // replaced it does not fade. Left alone it would keep complaining
      // about the value the user has just replaced.
      expect(find.byKey(CreateHouseholdScreen.errorBannerKey), findsNothing);
    });

    testWidgets('a failure after the user scrolled to the submit lands '
        'directly above it', (tester) async {
      // #209: at 200% text scale on a small window the form overflows, so the
      // user has scrolled down to reach the submit button. The banner used
      // to appear at the top of the page, above the viewport, and answering
      // the tap meant scrolling the user away from the button they pressed.
      useNarrowWindow(tester);
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      await tester.pumpWidget(
        MediaQuery(
          // Above MaterialApp on purpose: `MediaQuery.fromView` is inserted by
          // `View`, higher still, so this one wins for the subtree below.
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: harness(onCreated: (_) {}),
        ),
      );
      await openScreen(tester);

      final position = pageScrollOf(tester).position;
      expect(
        position.maxScrollExtent,
        greaterThan(0),
        reason:
            'sanity: at 200% scale this form must overflow the viewport, '
            'or there is nothing to scroll to',
      );
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inErrorBanner(_errorCopy), findsOneWidget, reason: 'sanity');
      // The revealed position, not merely "somewhere on screen": asserting
      // `top >= 0 && top < viewportHeight` would restate the widget's own
      // visibility guard.
      expect(
        bannerTop(tester),
        moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
        reason:
            'the banner leads with its top edge, one spacing step below '
            'the viewport start so it is not flush against the app bar',
      );
      final banner = tester.getRect(
        find.byKey(CreateHouseholdScreen.errorBannerKey),
      );
      final submit = tester.getRect(
        find.byKey(CreateHouseholdForm.submitButtonKey),
      );
      expect(
        submit.top - banner.bottom,
        BgeTokens.standard.spaceMd,
        reason: 'the answer sits on the button it answers (#211)',
      );
    });

    testWidgets('a failure submitted from the keyboard at the top of the page '
        'is revealed below it', (tester) async {
      // The other direction. The description field's "done" action submits
      // without the user scrolling to the button, so the banner above the
      // submit arrives below the viewport.
      useNarrowWindow(tester);
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: harness(onCreated: (_) {}),
        ),
      );
      await openScreen(tester);
      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'HQ',
      );
      pageScrollOf(tester).position.jumpTo(0);
      await tester.pumpAndSettle();

      await tester.showKeyboard(
        find.byKey(CreateHouseholdForm.descriptionFieldKey),
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        bannerTop(tester),
        moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
      );
    });

    testWidgets('a tap on a field while the failure is being revealed does '
        'not strand the banner (#233)', (tester) async {
      // #233's repro, and this file's only one since the banner moved above
      // the submit (#211). The tap's pointer-down holds the page's scroll
      // position, which cancels the running reveal. Before #233 nothing
      // retried it: measured then, the banner was left at 224 in a 344dp
      // viewport, its top on screen and the rest below. The banner now waits
      // for the tap to end and, since the finger never moved, reveals itself
      // again. This case is the canary the unthemed harness used to be.
      useNarrowWindow(tester);
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenThrow(StateError('db is down'));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: harness(onCreated: (_) {}),
        ),
      );
      await openScreen(tester);
      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'HQ',
      );
      pageScrollOf(tester).position.jumpTo(0);
      await tester.pumpAndSettle();

      await tester.showKeyboard(
        find.byKey(CreateHouseholdForm.descriptionFieldKey),
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      // Let the reveal start, then tap a field before it lands.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      expect(
        bannerTop(tester),
        moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
      );
    });

    testWidgets('after a failure the form keeps its input and a retry reaches '
        'the repository again', (tester) async {
      var attempt = 0;
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) throw StateError('db is down');
        return _draft();
      });

      String? created;
      await tester.pumpWidget(harness(onCreated: (id) => created = id));
      await openScreen(tester);

      await fillAndSubmit(tester, name: 'Game Night HQ');
      await tester.pumpAndSettle();

      expect(inErrorBanner(_errorCopy), findsOneWidget);
      // The typed name survives the failure — the user must not have to
      // retype it to retry.
      expect(find.text('Game Night HQ'), findsOneWidget);

      // The reach options put the button below the fold once the banner
      // shows above it.
      await tester.ensureVisible(
        find.byKey(CreateHouseholdForm.submitButtonKey),
      );
      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pumpAndSettle();

      expect(created, 'hh_server');
      verify(() => repo.create(name: 'Game Night HQ', reach: Reach.private))
          .called(2);
    });

    testWidgets('the chosen reach reaches the repository (#123)', (
      tester,
    ) async {
      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);

      await tester.enterText(
        find.byKey(CreateHouseholdForm.nameFieldKey),
        'HQ',
      );
      final friends = find.byKey(
        CreateHouseholdForm.reachOptionKey(Reach.friends),
      );
      await tester.ensureVisible(friends);
      await tester.tap(friends);
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(CreateHouseholdForm.submitButtonKey),
      );
      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pumpAndSettle();

      verify(() => repo.create(name: 'HQ', reach: Reach.friends)).called(1);
    });

    testWidgets('while the create is in flight the submit button is disabled '
        'and shows the localized progress label', (tester) async {
      final gate = Completer<_Draft>();
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      ).thenAnswer((_) => gate.future);

      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);

      await fillAndSubmit(tester);
      await tester.pump();

      final button = tester.widget<FilledButton>(
        find.descendant(
          of: find.byKey(CreateHouseholdForm.submitButtonKey),
          matching: find.byType(FilledButton),
        ),
      );
      expect(button.onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Creating household…'),
        findsOneWidget,
        reason: 'the in-flight button keeps an accessible name (#132)',
      );
      // The AppBar title is the same string as the submit label, so this
      // has to be scoped to the button to mean anything.
      expect(
        find.widgetWithText(FilledButton, 'Create household'),
        findsNothing,
      );

      gate.complete(_draft());
      await tester.pumpAndSettle();
    });

    // #928: a same-frame server round trip rebuilds the screen in place, for
    // the session opened again, while the form keeps its bloc. Its save leaves
    // the way it was made with, gated on its own session's lease.
    testWidgets('a create hands its id to the onCreated the screen was first '
        "built with, not a later build's", (tester) async {
      final gate = Completer<_Draft>();
      when(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
        ),
      ).thenAnswer((_) => gate.future);
      String? first;
      String? later;
      Widget screen(
        FakeSessionLease session,
        void Function(String) onCreated,
      ) => MaterialApp(
        theme: BgeTheme.light(),
        localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
        supportedLocales: HouseholdLocalizations.supportedLocales,
        home: CreateHouseholdScreen(
          repository: repo,
          sender: sender,
          session: session,
          onCreated: (_, householdId) => onCreated(householdId),
        ),
      );
      await tester.pumpWidget(screen(lease, (id) => first = id));
      await tester.pumpAndSettle();
      await fillAndSubmit(tester);
      await tester.pump();

      await tester.pumpWidget(screen(FakeSessionLease(), (id) => later = id));
      gate.complete(_draft());
      await tester.pumpAndSettle();

      expect(first, 'hh_server');
      expect(later, isNull);
    });

    testWidgets('a blank name never reaches the repository', (tester) async {
      await tester.pumpWidget(harness(onCreated: (_) {}));
      await openScreen(tester);

      await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
      await tester.pumpAndSettle();

      expect(find.text('Enter a name for your household.'), findsOneWidget);
      verifyNever(
        () => repo.create(
          name: any(named: 'name'),
          description: any(named: 'description'),
          reach: any(named: 'reach'),
        ),
      );
    });

    testWidgets('direct entry (no route beneath) reports the creation like any '
        'other — the fix for #162', (tester) async {
      // The app's route table always puts the list beneath this screen now
      // (#308), but the screen does not lean on that. This used to be the
      // defect: `maybePop` no-ops on a root route, so the user was told the
      // household was created while still sitting on the submitted form.
      //
      // #271 removes the situation instead of special-casing it. There is no
      // pop and no "did we arrive here directly?" branch, so this entry is not
      // a case the screen distinguishes at all — which is exactly what this
      // test now asserts.
      String? created;
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
          supportedLocales: HouseholdLocalizations.supportedLocales,
          home: CreateHouseholdScreen(
            repository: repo,
            sender: sender,
            session: lease,
            onCreated: (_, householdId) => created = householdId,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await fillAndSubmit(tester);
      await tester.pumpAndSettle();

      expect(inSnackBar(_syncedCopy), findsOneWidget);
      expect(
        created,
        'hh_server',
        reason: 'no route beneath is not a special case any more (#162)',
      );
    });

    // #464: the create outlives the form. Left while it is under way, it
    // still says how it went, on the page the user went back to, and goes
    // nowhere: the user already has.
    group('left mid-save', () {
      late Completer<_Draft> gate;
      late List<String> created;
      late CreateHouseholdBloc bloc;

      setUp(() => created = []);

      /// Submits a create that waits on [gate].
      Future<void> submitHeld(WidgetTester tester) async {
        // Made in the test body, inside its fake async zone: one made in
        // setUp completes outside it, where pumping never gets to it.
        gate = Completer<_Draft>();
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenAnswer((_) => gate.future);
        await tester.pumpWidget(harness(onCreated: created.add));
        await openScreen(tester);
        await fillAndSubmit(tester);
        await tester.pump();
        bloc = BlocProvider.of<CreateHouseholdBloc>(
          tester.element(find.byType(CreateHouseholdForm)),
        );
        expect(bloc.state, isA<CreateHouseholdSubmitting>());
      }

      /// Submits a create that waits on [gate], then goes back to the page
      /// beneath while it is under way.
      Future<void> submitThenLeave(WidgetTester tester) async {
        await submitHeld(tester);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(CreateHouseholdScreen), findsNothing);
      }

      Future<bool> closed(WidgetTester tester) async {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        return bloc.isClosed;
      }

      /// The page beneath is the only route: nothing was pushed or popped
      /// after the user went back.
      void expectStackUnchanged(WidgetTester tester) {
        expect(find.text('open'), findsOneWidget);
        expect(Navigator.of(tester.element(find.text('open'))).canPop(), false);
        expect(created, isEmpty);
      }

      testWidgets('left mid-save, the outcome is still said', (tester) async {
        await submitThenLeave(tester);
        // Kept for the create still under way.
        expect(await closed(tester), isFalse);

        gate.complete(_draft());
        await tester.pumpAndSettle();

        expect(inSnackBar(_syncedCopy), findsOneWidget);
        expectStackUnchanged(tester);
        expect(await closed(tester), isTrue);
      });

      testWidgets('left mid-save, a failure is still said', (tester) async {
        await submitThenLeave(tester);

        gate.completeError(StateError('db is down'));
        await tester.pumpAndSettle();

        expect(inSnackBar(_errorCopy), findsOneWidget);
        expectStackUnchanged(tester);
        expect(await closed(tester), isTrue);
      });

      testWidgets('left mid-save, nothing is said once the session has '
          'ended', (tester) async {
        await submitThenLeave(tester);
        lease.isLive = false;

        gate.complete(_draft());
        await tester.pumpAndSettle();

        expect(find.byType(SnackBar), findsNothing);
        expectStackUnchanged(tester);
        // Still closed: ending the session skips the message, not the close.
        expect(await closed(tester), isTrue);
      });

      // The shell ends a session in the same turn it routes away, and the
      // popped route stays mounted through its exit. A create that settles
      // there asks the lease (#694), is said as it would be once the form
      // had gone, and goes nowhere (#464).
      group("on the route's way out", () {
        /// Submits a create that waits on [gate], pops the form and, in the
        /// same turn when [endSession], ends the session, then pumps 50 ms
        /// into the exit.
        Future<void> submitThenPop(
          WidgetTester tester, {
          bool endSession = false,
        }) async {
          await submitHeld(tester);
          Navigator.of(tester.element(find.byType(CreateHouseholdForm))).pop();
          if (endSession) lease.isLive = false;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(CreateHouseholdScreen), findsOneWidget);
        }

        /// Lets the answer reach the screen, still inside the exit.
        Future<void> answer(WidgetTester tester, {required bool fails}) async {
          if (fails) {
            gate.completeError(StateError('db is down'));
          } else {
            gate.complete(_draft());
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(CreateHouseholdScreen), findsOneWidget);
        }

        /// The keys of the bars showing: a bar said again is a new key.
        Set<Key?> barKeys(WidgetTester tester) => {
          for (final bar in tester.widgetList<SnackBar>(find.byType(SnackBar)))
            bar.key,
        };

        for (final (name, fails) in [('lands', false), ('fails', true)]) {
          testWidgets('a create that $name after the session ended says '
              'nothing, and the bloc still closes', (tester) async {
            await submitThenPop(tester, endSession: true);

            await answer(tester, fails: fails);
            expect(find.byType(SnackBar), findsNothing);
            await tester.pumpAndSettle();

            expect(find.byType(SnackBar), findsNothing);
            expectStackUnchanged(tester);
            expect(await closed(tester), isTrue);
          });
        }

        for (final (name, fails, copy) in [
          ('lands', false, _syncedCopy),
          ('fails', true, _errorCopy),
        ]) {
          testWidgets('a create that $name is said once, and goes nowhere', (
            tester,
          ) async {
            await submitThenPop(tester);

            await answer(tester, fails: fails);
            // One bar, drawn in both pages' scaffolds while the exit runs.
            expect(inSnackBar(copy), findsWidgets);
            final said = barKeys(tester);
            expect(said, hasLength(1));
            await tester.pumpAndSettle();

            expect(inSnackBar(copy), findsOneWidget);
            expect(barKeys(tester), said);
            expectStackUnchanged(tester);
            expect(await closed(tester), isTrue);
          });
        }
      });
    });

    group('accessibility audit', () {
      Widget build(ThemeData theme) => harness(onCreated: (_) {}, theme: theme);

      Future<void> submitFilled(WidgetTester tester) async {
        await openScreen(tester);
        await tester.enterText(
          find.byKey(CreateHouseholdForm.nameFieldKey),
          'HQ',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(CreateHouseholdForm.submitButtonKey),
        );
        await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
        await tester.pumpAndSettle();
      }

      Future<void> rejectBlankName(WidgetTester tester) async {
        await openScreen(tester);
        await tester.ensureVisible(
          find.byKey(CreateHouseholdForm.submitButtonKey),
        );
        await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('Enter a name for your household.'), findsOneWidget);
      }

      Future<void> failCreate(WidgetTester tester) async {
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenThrow(StateError('db is down'));
        await submitFilled(tester);
        expect(
          find.byKey(CreateHouseholdScreen.errorBannerKey),
          findsOneWidget,
        );
      }

      Future<void> submitInFlight(WidgetTester tester) async {
        final gate = Completer<_Draft>();
        addTearDown(() => gate.complete(_draft()));
        when(
          () => repo.create(
            name: any(named: 'name'),
            description: any(named: 'description'),
            reach: any(named: 'reach'),
          ),
        ).thenAnswer((_) => gate.future);
        await openScreen(tester);
        await tester.enterText(
          find.byKey(CreateHouseholdForm.nameFieldKey),
          'HQ',
        );
        await tester.ensureVisible(
          find.byKey(CreateHouseholdForm.submitButtonKey),
        );
        await tester.tap(find.byKey(CreateHouseholdForm.submitButtonKey));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      }

      auditScreen('ready', build: build, arrange: openScreen);

      // No 'ready, scrolled to the end' or 'rejected submit, scrolled to the
      // end': both fit both viewports, so there is nothing below the fold.

      auditScreen('rejected submit', build: build, arrange: rejectBlankName);

      auditScreen('failure', build: build, arrange: failCreate);

      // The banner makes the page taller than the viewport, and every scroll
      // position that shows the submit button leaves the name field half
      // under the top edge, which Flutter's tap-target check fails at its
      // clipped size (#50). So the state is audited in a view tall enough for
      // the whole page.
      auditScreen(
        'failure, whole page',
        build: build,
        arrange: (tester) async {
          await useWholePage(tester);
          await failCreate(tester);
          expectWholePage(tester);
        },
      );

      // The busy submit button spins, so the page never settles.
      auditScreen(
        'submitting',
        build: build,
        arrange: submitInFlight,
        settle: false,
      );
    });
  });
}
