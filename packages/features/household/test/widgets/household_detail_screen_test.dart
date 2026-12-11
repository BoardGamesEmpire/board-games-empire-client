import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_game_pool.dart';
import '../support/fake_household_invite_remote.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

const _id = 'h-1';

Household _household(
  String id, {
  String name = 'Sunday Crew',
  String? description,
  Reach reach = Reach.unknown,
  LanguageTagRef? language,
}) => Household(
  id: id,
  name: name,
  description: description,
  reach: reach,
  language: language,
  languageTagId: language?.id,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  HouseholdRole? role = HouseholdRole.householdMember,
  String? username,
  String? displayName,
  String? avatarUrl,
}) => HouseholdMember(
  id: 'm-$userId',
  userId: userId,
  householdId: _id,
  role: role,
  username: username,
  displayName: displayName,
  avatarUrl: avatarUrl,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const _notFoundCopy = "We couldn't find this household";
const _refreshFailedCopy = "This may be out of date — we couldn't refresh it.";
const _retryCopy = 'Try again';
const _refreshingCopy = 'Refreshing\u2026';
const _errorCopy = "We couldn't open this household.";
const _onlineOnlyCopy = "Available when you're online";
const _unknownRoleCopy = "A role this app doesn't recognise";
const _settingsCopy = 'Household settings';
const _beneathCopy = 'The page beneath';

/// Pins the #270 detail screen against a mocked repository and hand-driven
/// streams: the four surfaces, the role rendering #270 specifies, the staleness
/// banner, and the reserved-`create`-id guard.
void main() {
  late _MockHouseholdRepository repository;
  late StreamController<List<Household>> households;
  late StreamController<List<HouseholdMember>> members;
  late HouseholdHydrationStatus status;

  /// [text] inside the "Your role" block. The user's own roster row says
  /// their role too (#304).
  Finder inRoleBlock(String text) => find.descendant(
    of: find.byKey(HouseholdDetailScreen.roleKey),
    matching: find.text(text),
  );

  setUp(() {
    repository = _MockHouseholdRepository();
    households = StreamController<List<Household>>.broadcast();
    members = StreamController<List<HouseholdMember>>.broadcast();
    status = HouseholdHydrationStatus();
    when(repository.watchHouseholds).thenAnswer((_) => households.stream);
    when(() => repository.watchMembers(any()))
        .thenAnswer((_) => members.stream);
    when(() => repository.getCurrentUserMember(any()))
        .thenAnswer((_) async => _member('u-me'));
  });

  tearDown(() {
    unawaited(households.close());
    unawaited(members.close());
    unawaited(status.close());
  });

  /// A status call the screen must hear before the cache's first answer
  /// goes before this is pumped, so the reading is replayed on subscribe
  /// rather than landing a turn after the cache event beside it.
  ///
  /// [pushed] makes the screen a route of its own over a page reading
  /// [_beneathCopy], as the app has it over the household list. [beneath]
  /// builds that page instead.
  Widget harness({
    String householdId = _id,
    void Function(BuildContext context)? onBack,
    Future<void> Function()? onRetry,
    TextScaler? textScaler,
    ThemeData? theme,
    HouseholdDepartures? departures,
    HouseholdInviteRemoteDataSource? invites,
    void Function(BuildContext context, String householdId)? onOpenSettings,
    void Function(BuildContext context, String householdId)? onNewEvent,
    HouseholdBlockBuilder? eventsSection,
    HouseholdBlockBuilder? gamesEntry,
    HouseholdMemberRemoteDataSource? members,
    Future<void> Function()? onMembershipChanged,
    ValueListenable<bool>? offline,
    bool pushed = false,
    WidgetBuilder? beneath,
  }) {
    final detail = HouseholdDetailScreen(
      householdId: householdId,
      repository: repository,
      hydration: status.watch(),
      onBack: onBack,
      onRetry: onRetry,
      departures: departures,
      invites: invites,
      onOpenSettings: onOpenSettings,
      onNewEvent: onNewEvent,
      eventsSection: eventsSection,
      gamesEntry: gamesEntry,
      members: members,
      onMembershipChanged: onMembershipChanged,
    );
    return MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
      supportedLocales: HouseholdLocalizations.supportedLocales,
      builder: (context, child) {
        // No scale of its own unless asked: an audit cell sets the view's.
        final app = textScaler == null
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              );
        if (offline == null) return app;
        // As the shell hosts it, above the navigator, so menus and dialogs
        // read it too.
        return ValueListenableBuilder<bool>(
          valueListenable: offline,
          child: app,
          builder: (context, isOffline, app) => BgeConnectivityScope(
            offline: isOffline,
            noticeShowing: isOffline,
            onlineOnlyReason: _onlineOnlyCopy,
            child: app!,
          ),
        );
      },
      home: pushed ? null : detail,
      routes: pushed
          ? {
              '/': beneath ?? (_) => const Scaffold(body: Text(_beneathCopy)),
              '/household': (_) => detail,
            }
          : const {},
      initialRoute: pushed ? '/household' : null,
    );
  }

  /// Lands the household plus its roster and lets the identity future
  /// resolve, which is the ordinary "screen has loaded" position.
  Future<void> settleWith(
    WidgetTester tester, {
    Household? household,
    List<HouseholdMember>? roster,
  }) async {
    households.add([household ?? _household(_id)]);
    members.add(roster ?? [_member('u-me')]);
    await tester.pumpAndSettle();
  }

  group('while the cache is filling', () {
    testWidgets('shows a spinner rather than a not-found', (tester) async {
      // A deep link can arrive before the drain has filled the cache. "We
      // couldn't find this household" shown to someone who has it is the
      // failure #267 exists to fix.
      status.started();
      await tester.pumpWidget(harness());
      households.add(const []);
      await tester.pump();

      expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);
      expect(find.text(_notFoundCopy), findsNothing);
    });

    testWidgets('waits for the roster before claiming a member count', (
      tester,
    ) async {
      await tester.pumpWidget(harness());
      households.add([_household(_id)]);
      // Two pumps rather than pumpAndSettle: the expected end state holds
      // a spinner, which never settles.
      await tester.pump();
      await tester.pump();

      expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);
      expect(find.text('No members'), findsNothing);
    });
  });

  group('the household', () {
    testWidgets('titles the page with its name', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(find.text('Sunday Crew'), findsOneWidget);
    });

    testWidgets('shows the description when there is one', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        household: _household(_id, description: 'Board games, every Sunday.'),
      );

      expect(find.text('Board games, every Sunday.'), findsOneWidget);
    });

    testWidgets('shows nothing in its place when there is not', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester, household: _household(_id));

      // No placeholder, no empty paragraph — the count moves up.
      expect(find.byKey(HouseholdDetailScreen.memberCountKey), findsOneWidget);
    });

    testWidgets('states who can see the household', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        household: _household(_id, reach: Reach.friends),
      );

      final reach = find.byKey(HouseholdDetailScreen.reachKey);
      expect(reach, findsOneWidget);
      expect(
        tester.widget<Text>(reach).data,
        'Who can see it: Members and their friends',
      );
    });

    testWidgets('states the language when there is one', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        household: _household(
          _id,
          language: const LanguageTagRef(
            id: 'l-pt',
            tag: 'pt-BR',
            name: 'Portuguese (Brazil)',
          ),
        ),
      );

      expect(
        tester.widget<Text>(find.byKey(HouseholdDetailScreen.languageKey)).data,
        'Language: Portuguese (Brazil)',
      );
    });

    testWidgets('omits an unknown reach and a missing language', (
      tester,
    ) async {
      await tester.pumpWidget(harness());
      // A language id with no cached name shows nothing here either.
      await settleWith(
        tester,
        household: _household(_id).copyWith(languageTagId: 'l-pt'),
      );

      expect(find.byKey(HouseholdDetailScreen.reachKey), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.languageKey), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.memberCountKey), findsOneWidget);
    });

    testWidgets('counts the roster, pluralised', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me'), _member('u-2'), _member('u-3')],
      );

      expect(find.text('3 members'), findsOneWidget);
    });

    testWidgets('says "1 member" rather than "1 members"', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester, roster: [_member('u-me')]);

      expect(find.text('1 member'), findsOneWidget);
    });
  });

  group('the current user role (#270)', () {
    testWidgets('names a known role', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(find.byKey(HouseholdDetailScreen.roleKey), findsOneWidget);
      expect(inRoleBlock('Owner'), findsOneWidget);
    });

    testWidgets('says an unknown role is unrecognised, not absent', (
      tester,
    ) async {
      // Post-#266 this is real data about a custom-role deployment — the
      // adapter throws on a malformed role rather than degrading into `unknown`
      // — so the screen reports it instead of hiding it.
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.unknown)],
      );

      expect(inRoleBlock(_unknownRoleCopy), findsOneWidget);
    });

    testWidgets('appears on the deep-link path, where the cache was cold', (
      tester,
    ) async {
      // The symptom the one-shot identity lookup produced: open the screen
      // cold, the hydrate lands the roster, and "Your role" was never
      // shown because the first (correct) answer to "who are you" was null.
      HouseholdMember? cached;
      when(() => repository.getCurrentUserMember(any()))
          .thenAnswer((_) async => cached);

      await tester.pumpWidget(harness());
      status.started();
      await tester.pump();

      cached = _member('u-me', role: HouseholdRole.householdOwner);
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(find.byKey(HouseholdDetailScreen.roleKey), findsOneWidget);
      expect(inRoleBlock('Owner'), findsOneWidget);
    });

    testWidgets('omits the block entirely for a null binding', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester, roster: [_member('u-me', role: null)]);

      expect(find.byKey(HouseholdDetailScreen.roleKey), findsNothing);
      expect(find.text('Your role'), findsNothing);
      // The rest of the screen is unaffected.
      expect(find.byKey(HouseholdDetailScreen.memberCountKey), findsOneWidget);
    });

    testWidgets('omits it when the current user could not be identified', (
      tester,
    ) async {
      when(() => repository.getCurrentUserMember(any()))
          .thenAnswer((_) async => null);

      await tester.pumpWidget(harness());
      await settleWith(tester, roster: [_member('u-other')]);

      expect(find.byKey(HouseholdDetailScreen.roleKey), findsNothing);
      expect(find.text('1 member'), findsOneWidget);
    });
  });

  group('the roster (#304)', () {
    Finder inRow(String userId, String text) => find.descendant(
      of: find.byKey(HouseholdDetailScreen.memberKey(userId)),
      matching: find.text(text),
    );

    testWidgets('names each member with their role', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', displayName: 'Alex'),
          _member(
            'u-2',
            role: HouseholdRole.householdOwner,
            displayName: 'Zed',
            username: 'zed99',
          ),
        ],
      );

      expect(inRow('u-2', 'Zed'), findsOneWidget);
      expect(inRow('u-2', 'Owner'), findsOneWidget);
      expect(find.text('zed99'), findsNothing);
    });

    testWidgets('names a member by username when they set no display name', (
      tester,
    ) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me'),
          _member('u-2', username: 'zed99'),
        ],
      );

      expect(inRow('u-2', 'zed99'), findsOneWidget);
    });

    testWidgets('lists them in the order the bloc gives', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', username: 'alexd'),
          _member('u-2', role: HouseholdRole.householdOwner, username: 'zed'),
        ],
      );

      final owner = tester.getTopLeft(
        find.byKey(HouseholdDetailScreen.memberKey('u-2')),
      );
      final me = tester.getTopLeft(
        find.byKey(HouseholdDetailScreen.memberKey('u-me')),
      );
      expect(owner.dy, lessThan(me.dy));
    });

    testWidgets("marks the current user's own row", (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester, roster: [_member('u-me', displayName: 'Alex')]);

      expect(inRow('u-me', 'Alex (you)'), findsOneWidget);
    });

    group('avatars (#603)', () {
      Finder avatarOf(String text) => find.widgetWithText(BgeAvatar, text);

      testWidgets("a named row shows the person's initials", (tester) async {
        await tester.pumpWidget(harness());
        await settleWith(
          tester,
          roster: [
            _member('u-me', username: 'alexd'),
            _member('u-2', displayName: 'Ada Lovelace'),
          ],
        );

        expect(avatarOf('AL'), findsOneWidget);
      });

      testWidgets("the current user's row takes initials from their name", (
        tester,
      ) async {
        // Not from "Ada Lovelace (you)", which would read AL(.
        await tester.pumpWidget(harness());
        await settleWith(
          tester,
          roster: [_member('u-me', displayName: 'Ada Lovelace')],
        );

        expect(inRow('u-me', 'Ada Lovelace (you)'), findsOneWidget);
        expect(avatarOf('AL'), findsOneWidget);
      });

      testWidgets('a row with an avatarUrl builds the image', (tester) async {
        await tester.pumpWidget(harness());
        await settleWith(
          tester,
          roster: [
            _member('u-me', username: 'alexd'),
            _member(
              'u-2',
              displayName: 'Ada Lovelace',
              avatarUrl: 'https://example.com/ada.png',
            ),
          ],
        );

        final image = tester.widget<Image>(find.byKey(BgeAvatar.imageKey));
        final resize = image.image as ResizeImage;
        expect(
          (resize.imageProvider as NetworkImage).url,
          'https://example.com/ada.png',
        );
      });

      testWidgets('an unnamed row shows the icon', (tester) async {
        await tester.pumpWidget(harness());
        await settleWith(
          tester,
          roster: [
            _member('u-me', username: 'alexd'),
            _member('u-2', role: HouseholdRole.householdAdmin),
          ],
        );

        expect(
          find.descendant(
            of: find.byType(BgeAvatar),
            matching: find.byIcon(Icons.person_outline),
          ),
          findsOneWidget,
        );
      });

      testWidgets("the row's spoken label is unchanged", (tester) async {
        await tester.pumpWidget(harness());
        await settleWith(
          tester,
          roster: [
            _member('u-me', username: 'alexd'),
            _member('u-2', displayName: 'Ada Lovelace'),
          ],
        );

        expect(
          tester.getSemantics(inRow('u-2', 'Ada Lovelace')).label,
          'Ada Lovelace\nMember',
        );
        // The initials never reach a screen reader, in this row or another.
        expect(find.bySemanticsLabel('AL'), findsNothing);
      });
    });

    testWidgets("the current user's row without a name reads You", (
      tester,
    ) async {
      // The owner row a local create synthesizes, until a hydrate replaces
      // it with the server's.
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(inRow('u-me', 'You'), findsOneWidget);
      expect(inRow('u-me', 'Owner'), findsOneWidget);
    });

    testWidgets('another member without a name reads as their role alone', (
      tester,
    ) async {
      // "Member" over a role of member would say it twice.
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', username: 'alexd'),
          _member('u-2', role: HouseholdRole.householdAdmin),
          _member('u-3'),
        ],
      );

      expect(inRow('u-2', 'Admin'), findsOneWidget);
      expect(inRow('u-2', 'Member'), findsNothing);
      expect(inRow('u-3', 'Member'), findsOneWidget);
    });

    testWidgets('another member with neither a name nor a role reads Member', (
      tester,
    ) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', username: 'alexd'),
          _member('u-2', role: null),
        ],
      );

      expect(inRow('u-2', 'Member'), findsOneWidget);
    });

    testWidgets('every member has a row, named or not', (tester) async {
      // The list is as long as the count beside it.
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me'),
          _member('u-2', username: 'zed'),
          _member('u-3'),
        ],
      );

      expect(find.text('3 members'), findsOneWidget);
      for (final userId in ['u-me', 'u-2', 'u-3']) {
        expect(
          find.byKey(HouseholdDetailScreen.memberKey(userId)),
          findsOneWidget,
          reason: userId,
        );
      }
      expect(inRow('u-me', 'You'), findsOneWidget);
    });

    testWidgets('the count heads the list', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(
        tester.getSemantics(find.byKey(HouseholdDetailScreen.memberCountKey)),
        isSemantics(isHeader: true),
      );
      // A section of the page, under its title in the app bar (#1101).
      headingNode(tester, '1 member', level: 2);
    });

    testWidgets('each row is one semantics node', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', username: 'alexd'),
          _member(
            'u-2',
            role: HouseholdRole.householdOwner,
            displayName: 'Zed',
          ),
        ],
      );

      final label = tester
          .getSemantics(find.byKey(HouseholdDetailScreen.memberKey('u-2')))
          .label;
      expect(label, contains('Zed'));
      expect(label, contains('Owner'));
    });

    testWidgets('a member without a role shows no role line', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [
          _member('u-me', username: 'alexd'),
          _member('u-2', role: null, displayName: 'Zed'),
        ],
      );

      expect(
        find.descendant(
          of: find.byKey(HouseholdDetailScreen.memberKey('u-2')),
          matching: find.byType(Text),
        ),
        findsOneWidget,
      );
      expect(inRow('u-2', 'Zed'), findsOneWidget);
    });
  });

  testWidgets('never flashes "No members" before the roster arrives', (
    tester,
  ) async {
    // The household and its roster arrive on separate streams, so the
    // household can briefly be on screen with an empty roster.
    status.started();
    await tester.pumpWidget(harness());
    members.add(const []);
    households.add([_household(_id)]);
    await tester.pump();
    await tester.pump();

    expect(find.text('No members'), findsNothing);
    expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);

    members.add([_member('u-me'), _member('u-2')]);
    await tester.pumpAndSettle();

    expect(find.text('2 members'), findsOneWidget);
  });

  testWidgets('keeps the household on screen when a reconcile moves it to '
      "the server's id (#306)", (tester) async {
    // A household created offline, open under its local id when the server
    // confirms it. The reconcile deletes the local row, so the list loses
    // it and its roster empties; the repository records where it went.
    String? reconciledTo;
    when(() => repository.reconciledHouseholdId(_id))
        .thenAnswer((_) => reconciledTo);
    status.finished(HydrateOutcome.complete);
    await tester.pumpWidget(harness());
    await settleWith(tester);
    expect(find.text('Sunday Crew'), findsOneWidget);

    void expectStillShown() {
      expect(find.text('Sunday Crew'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.loadingKey), findsNothing);
    }

    reconciledTo = 'hh_server';
    members.add(const []);
    await tester.pump();
    expectStillShown();

    households.add([_household('hh_server')]);
    await tester.pump();
    expectStillShown();

    members.add([_member('u-me')]);
    await tester.pumpAndSettle();
    expectStillShown();
  });

  group('not found', () {
    testWidgets('renders once the hydrate has settled', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness());
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(find.text(_notFoundCopy), findsOneWidget);
    });

    FocusNode notFoundHeading(WidgetTester tester) => Focus.of(
      tester.element(find.byKey(HouseholdDetailScreen.notFoundHeadingKey)),
    );

    testWidgets('a not-found page replacing a page that had focus focuses its '
        'heading, and a screen reader is told so (#743)', (tester) async {
      final semantics = tester.ensureSemantics();
      // Disposed in a finally, not a teardown: flutter_test checks for live
      // handles before teardowns run.
      try {
        status.finished(HydrateOutcome.complete);
        await tester.pumpWidget(harness(onOpenSettings: (_, _) {}));
        await settleWith(tester);
        final settings = Focus.of(
          tester.element(
            find.descendant(
              of: find.byKey(HouseholdDetailScreen.settingsKey),
              matching: find.byType(Icon),
            ),
          ),
        )..requestFocus();
        await tester.pump();
        expect(settings.hasPrimaryFocus, isTrue);

        households.add(const []);
        await tester.pumpAndSettle();

        expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
        expect(notFoundHeading(tester).hasPrimaryFocus, isTrue);
        // No Tab stop of its own: the next Tab goes on from the top of the
        // page.
        expect(notFoundHeading(tester).skipTraversal, isTrue);
        final node = headingNode(tester, _notFoundCopy, level: 2);
        expect(node.flagsCollection.isHeader, isTrue);
        expect(node.headingLevel, 2);
        // Focusable and focused: a node that can't take focus reads none.
        expect(node.flagsCollection.isFocused, Tristate.isTrue);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('a not-found page replacing a page that had no focus does '
        'nothing (#743)', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness(onOpenSettings: (_, _) {}));
      await settleWith(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(notFoundHeading(tester).hasFocus, isFalse);
    });

    testWidgets('a not-found page that is the first thing built does nothing '
        '(#743)', (tester) async {
      await tester.pumpWidget(harness(householdId: 'create'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(notFoundHeading(tester).hasFocus, isFalse);
    });

    testWidgets('focus the user moves on once the heading has it stays where '
        'they put it (#743)', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(
        harness(onOpenSettings: (_, _) {}, onBack: (_) {}),
      );
      await settleWith(tester);
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.settingsKey),
            matching: find.byType(Icon),
          ),
        ),
      ).requestFocus();
      await tester.pump();

      households.add(const []);
      // Drawn, and the post-frame hand-off has run: the page now shows the
      // not-found page with its heading focused. Moving on from there is the
      // user's.
      await tester.pumpAndSettle();
      final back = Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.notFoundBackKey),
            matching: find.byType(Icon),
          ),
        ),
      )..requestFocus();
      await tester.pump();

      expect(back.hasPrimaryFocus, isTrue);
      expect(notFoundHeading(tester).hasFocus, isFalse);
    });

    testWidgets('focus the user moves between the build and the hand-off '
        'after it stays where they put it (#743)', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(
        harness(onOpenSettings: (_, _) {}, onBack: (_) {}),
      );
      await settleWith(tester);
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.settingsKey),
            matching: find.byType(Icon),
          ),
        ),
      ).requestFocus();
      await tester.pump();

      // After every frame until the not-found page is built, and in the
      // frame that builds it before its own hand-off, which it asks for as
      // it is built: callbacks after a frame run in the order they were
      // asked for. The move is applied at once, as one made before the
      // hand-off runs would be by then.
      FocusNode? back;
      void moveOnceBuilt(Duration _) {
        final button = find.descendant(
          of: find.byKey(HouseholdDetailScreen.notFoundBackKey),
          matching: find.byType(Icon),
        );
        if (button.evaluate().isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback(moveOnceBuilt);
          return;
        }
        back = Focus.of(tester.element(button))..requestFocus();
        FocusManager.instance.applyFocusChangesIfNeeded();
        expect(notFoundHeading(tester).hasFocus, isFalse);
      }

      WidgetsBinding.instance.addPostFrameCallback(moveOnceBuilt);
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(back, isNotNull);
      expect(back!.hasPrimaryFocus, isTrue);
      expect(notFoundHeading(tester).hasFocus, isFalse);
    });

    testWidgets('offers a way back to the list', (tester) async {
      // The body's own button, beside the app bar's back: on this surface
      // leaving is the likely intent.
      var backs = 0;
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness(onBack: (_) => backs++));
      households.add(const []);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pump();

      expect(backs, 1);
    });

    testWidgets('drops the way back where the caller offers none', (
      tester,
    ) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness());
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundBackKey), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
    });

    testWidgets('says it could not check when the refresh failed too', (
      tester,
    ) async {
      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(harness());
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(find.text(_refreshFailedCopy), findsOneWidget);
    });

    testWidgets('answers a literal `create` id without asking the repository', (
      tester,
    ) async {
      // Belt to the route table's braces (#270). `create` is a route of its
      // own; if it ever resolves as an id, it must not become a query.
      await tester.pumpWidget(harness(householdId: 'create'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      verifyNever(repository.watchHouseholds);
      verifyNever(() => repository.watchMembers(any()));
    });

    testWidgets('a household detail with id deleted shows not-found without '
        'a read', (tester) async {
      // `/household/deleted` is the Recently deleted page (#461), declared
      // before the id route as create is. The same belt.
      await tester.pumpWidget(harness(householdId: 'deleted'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      verifyNever(repository.watchHouseholds);
      verifyNever(() => repository.watchMembers(any()));
    });
  });

  group('staleness', () {
    testWidgets('banners a failed refresh over the household', (tester) async {
      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(
        find.byKey(HouseholdDetailScreen.refreshBannerKey),
        findsOneWidget,
      );
      expect(find.text(_refreshFailedCopy), findsOneWidget);
      // Annotated, not hidden.
      expect(find.text('Sunday Crew'), findsOneWidget);
    });

    testWidgets('says nothing when the refresh succeeded', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(find.byKey(HouseholdDetailScreen.refreshBannerKey), findsNothing);
    });
  });

  group('when the read fails', () {
    testWidgets('shows the error surface and no household', (tester) async {
      await tester.pumpWidget(harness());
      households.addError(StateError('unauthenticated'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.errorKey), findsOneWidget);
      expect(find.text(_errorCopy), findsOneWidget);
    });

    testWidgets('recovers when the stream delivers rows again', (tester) async {
      await tester.pumpWidget(harness());
      households.addError(StateError('unauthenticated'));
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.errorKey), findsOneWidget);

      await settleWith(tester);

      expect(find.byKey(HouseholdDetailScreen.errorKey), findsNothing);
      expect(find.text('Sunday Crew'), findsOneWidget);
    });
  });

  group('pushed over another route, every surface has a way back', () {
    // The app's route table always puts the list beneath this screen
    // (#308), and the app bar's back button is the way back to it. Every
    // surface is titled so that it has one. The error surface is the case
    // that matters most: it can replace a household that already rendered,
    // and on desktop there is nothing else to press.
    Future<void> pushDetail(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: BgeTheme.light(),
          localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
          supportedLocales: HouseholdLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => HouseholdDetailScreen(
                      householdId: _id,
                      repository: repository,
                      hydration: status.watch(),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      // Fixed pumps, not pumpAndSettle: the first-read spinner animates
      // forever. One second covers the push transition.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> expectBackLeaves(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(HouseholdDetailScreen), findsNothing);
      expect(find.text('open'), findsOneWidget);
    }

    testWidgets('while the first read has not answered', (tester) async {
      await pushDetail(tester);
      expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);

      await expectBackLeaves(tester);
    });

    testWidgets('once the household has rendered', (tester) async {
      await pushDetail(tester);
      await settleWith(tester);
      expect(find.text('Sunday Crew'), findsOneWidget);

      await expectBackLeaves(tester);
    });

    testWidgets('after a read fails under a household that had rendered', (
      tester,
    ) async {
      await pushDetail(tester);
      await settleWith(tester);
      expect(find.text('Sunday Crew'), findsOneWidget);

      households.addError(StateError('the cache read broke'));
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.errorKey), findsOneWidget);

      await expectBackLeaves(tester);
    });
  });

  testWidgets('lays out at the 200% text scale the app guarantees', (
    tester,
  ) async {
    // The list's badge had to move out of `ListTile.trailing` for exactly
    // this reason (#269); this screen is a column, but the guarantee is
    // worth pinning rather than assuming.
    useViewSize(tester, const Size(320, 800));

    await tester.pumpWidget(
      harness(
        textScaler: const TextScaler.linear(2),
        // The owner gets a menu beside the long name, which has to wrap
        // around it (#480).
        members: _MockMemberRemote(),
        onMembershipChanged: () async {},
        onNewEvent: (_, _) {},
      ),
    );
    await settleWith(
      tester,
      household: _household(_id, description: 'Board games, every Sunday.'),
      roster: [
        _member('u-me', role: HouseholdRole.householdOwner),
        // A long name has to wrap inside the pane (#304).
        _member(
          'u-2',
          displayName:
              'Maximiliana Theodora Wolfeschlegelsteinhausen-Bergdorff',
        ),
      ],
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(HouseholdDetailScreen.memberCountKey), findsOneWidget);
    expect(find.byKey(HouseholdDetailScreen.memberKey('u-2')), findsOneWidget);
    expect(find.byKey(HouseholdDetailScreen.newEventKey), findsOneWidget);
    expect(
      find.byKey(HouseholdDetailScreen.memberActionsKey('u-2')),
      findsOneWidget,
    );
  });

  testWidgets('lays out the not-found page under a refreshing banner at the '
      '200% text scale (#453)', (tester) async {
    // The banner's refreshing state swaps its copy and disables its retry,
    // and the page it sits on is the not-found one, which keeps the banner
    // through the press. A guard, not a fix: the ready page above is the
    // only one that has been measured at this size.
    useViewSize(tester, const Size(320, 640));
    final pass = Completer<void>();

    // An absence an earlier pass confirmed, and a later one failed under.
    status
      ..started()
      ..finished(HydrateOutcome.complete)
      ..started()
      ..finished(HydrateOutcome.failed);
    await tester.pumpWidget(
      harness(
        textScaler: const TextScaler.linear(2),
        onBack: (_) {},
        onRetry: () => pass.future,
      ),
    );
    households.add(const []);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(HouseholdDetailScreen.refreshRetryKey));
    await tester.pump();
    status.started();
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
    expect(find.text(_notFoundCopy), findsOneWidget);
    // The banner's message and the busy button's own label.
    expect(find.text(_refreshingCopy), findsNWidgets(2));
    final retry = find.byKey(HouseholdDetailScreen.refreshRetryKey);
    // Enabled and inert, so it keeps focus (#607).
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    // Both wholly on screen, not merely built somewhere down the scroll.
    const window = Rect.fromLTWH(0, 0, 320, 640);
    for (final finder in [retry, find.text(_refreshingCopy).first]) {
      final rect = tester.getRect(finder);
      expect(window.intersect(rect), rect);
    }

    pass.complete();
    status.finished(HydrateOutcome.complete);
    await tester.pumpAndSettle();
  });

  group('the retry on the refresh banner (#300)', () {
    testWidgets('runs a pass and says so, over the household', (tester) async {
      final pass = Completer<void>();
      var calls = 0;

      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(
        harness(
          onRetry: () {
            calls++;
            return pass.future;
          },
        ),
      );
      await settleWith(tester);
      expect(find.text(_retryCopy), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.refreshRetryKey));
      await tester.pump();
      status.started();
      await tester.pump();

      expect(calls, 1);
      // Two of them: the banner's message, and the disabled button's own
      // label — it keeps a name rather than becoming a bare spinner
      // (`BgeSubmitButton`'s contract, #163).
      expect(find.text(_refreshingCopy), findsNWidgets(2));
      expect(find.text(_refreshFailedCopy), findsNothing);
      // Annotated, not hidden — the same rule the failed banner follows.
      expect(find.text('Sunday Crew'), findsOneWidget);

      pass.complete();
      status.finished(HydrateOutcome.complete);
      await tester.pumpAndSettle();

      expect(find.text(_refreshingCopy), findsNothing);
      expect(find.text(_refreshFailedCopy), findsNothing);
    });

    testWidgets('is offered on an unverified absence, where it is worth the '
        'most (#300)', (tester) async {
      // A household missing from a cache whose last pass failed may well
      // exist on the server. This is the one surface where the retry can
      // change what is on screen rather than only how fresh it is.
      final pass = Completer<void>();
      var calls = 0;

      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(
        harness(
          onRetry: () {
            calls++;
            return pass.future;
          },
        ),
      );
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.refreshRetryKey));
      await tester.pump();
      status.started();
      await tester.pump();

      expect(calls, 1);
      // #270's rule takes over from here: an absence with a pass running is
      // unknown rather than missing, so the screen stops asserting it.
      expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);
      expect(find.text(_notFoundCopy), findsNothing);

      pass.complete();
      status.finished(HydrateOutcome.failed);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(find.text(_refreshFailedCopy), findsOneWidget);
    });

    testWidgets('says so on an absence an earlier pass confirmed', (
      tester,
    ) async {
      // That absence is an answer, so the pass does not turn the page into
      // the spinner, and the failure keeps the banner up through it (#453).
      // The banner is all that can say the press did something.
      final pass = Completer<void>();
      var calls = 0;

      status
        ..started()
        ..finished(HydrateOutcome.complete)
        ..started()
        ..finished(HydrateOutcome.failed);
      await tester.pumpWidget(
        harness(
          onRetry: () {
            calls++;
            return pass.future;
          },
        ),
      );
      households.add(const []);
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(find.text(_refreshFailedCopy), findsOneWidget);

      await tester.tap(find.byKey(HouseholdDetailScreen.refreshRetryKey));
      await tester.pump();
      status.started();
      await tester.pump();
      await tester.pump();

      expect(calls, 1);
      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(
        find.byKey(HouseholdDetailScreen.refreshBannerKey),
        findsOneWidget,
      );
      // The banner's message and the busy button's own label.
      expect(find.text(_refreshingCopy), findsNWidgets(2));
      expect(find.text(_refreshFailedCopy), findsNothing);
      expect(
        tester
            .widget<TextButton>(
              find.byKey(HouseholdDetailScreen.refreshRetryKey),
            )
            .onPressed,
        // Enabled and inert, so it keeps focus (#607).
        isNotNull,
      );

      pass.complete();
      status.finished(HydrateOutcome.complete);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.refreshBannerKey), findsNothing);
    });

    testWidgets('is not offered where the composition cannot refresh (#137)', (
      tester,
    ) async {
      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(find.text(_refreshFailedCopy), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.refreshRetryKey), findsNothing);
    });

    testWidgets('a pass nobody asked for is not announced (#300)', (
      tester,
    ) async {
      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(harness(onRetry: () async {}));
      await settleWith(tester);

      status.started();
      // Two pumps, so anything the pass changed is on screen: the status
      // event reaches the bloc on one microtask turn and a rebuild would
      // land on the next.
      await tester.pump();
      await tester.pump();

      expect(find.text(_refreshingCopy), findsNothing);
      // The failure it may be about to clear stays up until it does (#453).
      expect(find.text(_refreshFailedCopy), findsOneWidget);
    });

    testWidgets('a pass nobody asked for does not take focus off the retry', (
      tester,
    ) async {
      // A banner that dropped when any pass started took its retry, and a
      // keyboard user's place, with it (#453).
      FocusNode retryFocus() => Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.refreshRetryKey),
            matching: find.text(_retryCopy),
          ),
        ),
      );

      status.finished(HydrateOutcome.failed);
      await tester.pumpWidget(harness(onRetry: () async {}));
      await settleWith(tester);
      retryFocus().requestFocus();
      await tester.pump();
      expect(retryFocus().hasPrimaryFocus, isTrue);

      status.started();
      // Two pumps, so a banner that did drop would be gone by now: the
      // status event reaches the bloc on one microtask turn and a rebuild
      // would land on the next.
      await tester.pump();
      await tester.pump();

      expect(find.byKey(HouseholdDetailScreen.refreshRetryKey), findsOneWidget);
      expect(retryFocus().hasPrimaryFocus, isTrue);
    });
  });

  group('the New event row (#499)', () {
    late List<String> created;

    setUp(() => created = []);

    Widget withNewEvent() =>
        harness(onNewEvent: (_, householdId) => created.add(householdId));

    /// Opens the household as someone holding [role].
    Future<void> openAs(WidgetTester tester, HouseholdRole? role) async {
      await tester.pumpWidget(withNewEvent());
      await settleWith(tester, roster: [_member('u-me', role: role)]);
    }

    testWidgets('a focused New event row is ringed (#758)', (tester) async {
      await tester.pumpWidget(withNewEvent());
      await settleWith(tester);

      expect(
        await keyboardFocusShowsRing(tester, find.text('New event')),
        isTrue,
      );
    });

    testWidgets('New event shows for a member and calls onNewEvent with the '
        'household id', (tester) async {
      await tester.pumpWidget(withNewEvent());
      await settleWith(tester);

      expect(
        find.descendant(
          of: find.byKey(HouseholdDetailScreen.newEventKey),
          matching: find.text('New event'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(HouseholdDetailScreen.newEventKey));
      await tester.pump();

      expect(created, [_id]);
    });

    testWidgets('New event shows for an owner and an admin too', (
      tester,
    ) async {
      for (final role in [
        HouseholdRole.householdOwner,
        HouseholdRole.householdAdmin,
      ]) {
        await tester.pumpWidget(const SizedBox());
        await openAs(tester, role);

        expect(
          find.byKey(HouseholdDetailScreen.newEventKey),
          findsOneWidget,
          reason: '$role',
        );
      }
    });

    testWidgets('New event is hidden for a guest', (tester) async {
      // A guest lacks `create:event:household`: the server would refuse.
      await openAs(tester, HouseholdRole.householdGuest);

      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsNothing);
    });

    testWidgets('New event is hidden for an unrecognised role, or none', (
      tester,
    ) async {
      for (final role in [null, HouseholdRole.unknown]) {
        await tester.pumpWidget(const SizedBox());
        await openAs(tester, role);

        expect(
          find.byKey(HouseholdDetailScreen.newEventKey),
          findsNothing,
          reason: '$role',
        );
      }
    });

    testWidgets('New event is hidden on a local-only household', (
      tester,
    ) async {
      // The server has never heard of its id, so a create would name one it
      // can't resolve.
      await tester.pumpWidget(withNewEvent());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsNothing);
    });

    testWidgets('no onNewEvent, no New event row', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsNothing);
    });

    testWidgets('with no events and no games, New event comes after the '
        "viewer's role", (tester) async {
      await tester.pumpWidget(withNewEvent());
      await settleWith(tester);

      expect(
        tester.getTopLeft(find.byKey(HouseholdDetailScreen.newEventKey)).dy,
        greaterThan(
          tester.getBottomLeft(find.byKey(HouseholdDetailScreen.roleKey)).dy,
        ),
      );
    });
  });

  group('the Events block (#503)', () {
    const sectionKey = Key('section');
    late List<String> built;

    setUp(() => built = []);

    Widget section(BuildContext context, String householdId) {
      built.add(householdId);
      return const Placeholder(key: sectionKey, fallbackHeight: 40);
    }

    Widget withSection() =>
        harness(eventsSection: section, onNewEvent: (_, _) {});

    testWidgets('passes the household id to the events section, after the '
        'roster', (tester) async {
      await tester.pumpWidget(
        harness(
          eventsSection: section,
          members: _MockMemberRemote(),
          onMembershipChanged: () async {},
          onBack: (_) {},
        ),
      );
      await settleWith(
        tester,
        roster: [_member('u-me')],
      );

      expect(built, everyElement(_id));
      expect(built, isNotEmpty);
      expect(find.byKey(sectionKey), findsOneWidget);
      expect(find.text('Events'), findsOneWidget);
      final top = tester.getTopLeft(find.byKey(sectionKey)).dy;
      expect(
        top,
        greaterThan(
          tester
              .getBottomLeft(find.byKey(HouseholdDetailScreen.memberCountKey))
              .dy,
        ),
      );
      // Leave has moved to the household settings screen (#1272).
      expect(find.text('Leave household'), findsNothing);
    });

    testWidgets('the heading is a header', (tester) async {
      await tester.pumpWidget(withSection());
      await settleWith(tester);

      final semantics = tester.getSemantics(
        find.byKey(HouseholdDetailScreen.eventsHeadingKey),
      );
      expect(semantics.flagsCollection.isHeader, isTrue);
      // A section of the page, under its title in the app bar (#1101).
      headingNode(tester, 'Events', level: 2);
    });

    testWidgets('New event sits under the section, with the same gate', (
      tester,
    ) async {
      await tester.pumpWidget(withSection());
      await settleWith(tester);

      expect(
        tester.getTopLeft(find.byKey(HouseholdDetailScreen.newEventKey)).dy,
        greaterThan(tester.getBottomLeft(find.byKey(sectionKey)).dy),
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(withSection());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdGuest)],
      );

      expect(find.byKey(sectionKey), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsNothing);
    });

    testWidgets("no section for a household the server doesn't know yet", (
      tester,
    ) async {
      await tester.pumpWidget(withSection());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
      );

      expect(find.byKey(sectionKey), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.eventsHeadingKey), findsNothing);
      expect(built, isEmpty);
    });

    testWidgets("a reconcile builds a new section for the server's id", (
      tester,
    ) async {
      String? reconciledTo;
      when(() => repository.reconciledHouseholdId(_id))
          .thenAnswer((_) => reconciledTo);
      status.finished(HydrateOutcome.complete);
      var disposed = 0;
      await tester.pumpWidget(
        harness(
          eventsSection: (context, id) {
            built.add(id);
            return _Probe(key: sectionKey, onDispose: () => disposed++);
          },
        ),
      );
      await settleWith(tester);
      expect(built, [_id]);

      reconciledTo = 'h-srv';
      members.add(const []);
      await tester.pump();
      households.add([_household('h-srv')]);
      await tester.pump();
      members.add([_member('u-me')]);
      await tester.pumpAndSettle();

      expect(built, contains('h-srv'));
      expect(disposed, 1);
      expect(find.byKey(sectionKey), findsOneWidget);
    });

    testWidgets('without a section there is no Events heading, and New event '
        'stays', (tester) async {
      await tester.pumpWidget(harness(onNewEvent: (_, _) {}));
      await settleWith(tester);

      expect(find.byKey(HouseholdDetailScreen.eventsHeadingKey), findsNothing);
      expect(find.text('Events'), findsNothing);
      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsOneWidget);
    });

    testWidgets('lays out at 320dp and 2.0 text', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        harness(
          textScaler: const TextScaler.linear(2),
          onNewEvent: (_, _) {},
          eventsSection: (_, _) => const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Saturday night marathon of very long board games'),
              Text('Sunday afternoon gathering with an extremely long title'),
            ],
          ),
        ),
      );
      await settleWith(tester);

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(HouseholdDetailScreen.eventsHeadingKey),
        findsOneWidget,
      );
    });
  });

  group('the Games entry (#492)', () {
    const sectionKey = Key('section');
    const entryKey = Key('games');
    late List<String> built;

    setUp(() => built = []);

    Widget entry(BuildContext context, String householdId) {
      built.add(householdId);
      return const Placeholder(key: entryKey, fallbackHeight: 40);
    }

    testWidgets('sits under the events block, before New event, and passes '
        'the household id', (tester) async {
      await tester.pumpWidget(
        harness(
          eventsSection: (_, _) =>
              const Placeholder(key: sectionKey, fallbackHeight: 40),
          gamesEntry: entry,
          onNewEvent: (_, _) {},
        ),
      );
      await settleWith(tester);

      expect(built, isNotEmpty);
      expect(built, everyElement(_id));
      expect(
        tester.getTopLeft(find.byKey(entryKey)).dy,
        greaterThan(tester.getBottomLeft(find.byKey(sectionKey)).dy),
      );
      expect(
        tester.getTopLeft(find.byKey(HouseholdDetailScreen.newEventKey)).dy,
        greaterThan(tester.getBottomLeft(find.byKey(entryKey)).dy),
      );
    });

    testWidgets('every role sees it, a guest too', (tester) async {
      await tester.pumpWidget(harness(gamesEntry: entry));
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdGuest)],
      );

      expect(find.byKey(entryKey), findsOneWidget);
    });

    testWidgets("no entry for a household the server doesn't know yet", (
      tester,
    ) async {
      await tester.pumpWidget(harness(gamesEntry: entry));
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
      );

      expect(find.byKey(entryKey), findsNothing);
      expect(built, isEmpty);
    });

    testWidgets("a reconcile builds a new entry for the server's id", (
      tester,
    ) async {
      String? reconciledTo;
      when(() => repository.reconciledHouseholdId(_id))
          .thenAnswer((_) => reconciledTo);
      status.finished(HydrateOutcome.complete);
      var disposed = 0;
      await tester.pumpWidget(
        harness(
          gamesEntry: (context, id) {
            built.add(id);
            return _Probe(key: entryKey, onDispose: () => disposed++);
          },
        ),
      );
      await settleWith(tester);
      expect(built, [_id]);

      reconciledTo = 'h-srv';
      members.add(const []);
      await tester.pump();
      households.add([_household('h-srv')]);
      await tester.pump();
      members.add([_member('u-me')]);
      await tester.pumpAndSettle();

      expect(built, contains('h-srv'));
      expect(disposed, 1);
      expect(find.byKey(entryKey), findsOneWidget);
    });

    testWidgets('sits beside the events section', (tester) async {
      // Both are keyed on the household's id, in the same Column.
      await tester.pumpWidget(
        harness(
          eventsSection: (_, _) =>
              const Placeholder(key: sectionKey, fallbackHeight: 40),
          gamesEntry: entry,
        ),
      );
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(sectionKey), findsOneWidget);
      expect(find.byKey(entryKey), findsOneWidget);
    });

    testWidgets('the real entry shows the cached count and opens', (
      tester,
    ) async {
      final pool = FakeGamePoolRepository()
        ..store(_id, [
          GamePoolGame(
            gameId: 'g1',
            title: 'Azul',
            owners: [gamePoolOwner('sam', 'Tabletop', name: 'Sam')],
          ),
          const GamePoolGame(gameId: 'g2', title: 'Catan', owners: []),
        ]);
      var opened = 0;
      await tester.pumpWidget(
        harness(
          gamesEntry: (_, id) => HouseholdGamesEntry(
            householdId: id,
            repository: pool,
            onOpen: () => opened++,
          ),
        ),
      );
      await settleWith(tester);

      expect(find.text('Games'), findsOneWidget);
      expect(find.text('2 games'), findsOneWidget);
      await tester.ensureVisible(find.byKey(HouseholdGamesEntry.entryKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdGamesEntry.entryKey));
      await tester.pumpAndSettle();

      expect(opened, 1);
    });

    group("the household screen's read", () {
      late FakeGamePoolRepository pool;
      late FakeGamePoolRemote remote;
      late HouseholdGamePoolSync sync;

      setUp(() {
        pool = FakeGamePoolRepository();
        remote = FakeGamePoolRemote();
        sync = HouseholdGamePoolSync(
          repository: pool,
          remote: remote,
          userId: 'u-me',
        );
      });

      tearDown(() => sync.close());

      Widget withRealEntry() => harness(
        gamesEntry: (_, id) => HouseholdGamesEntry(
          householdId: id,
          repository: pool,
          sync: sync,
          onOpen: () {},
        ),
      );

      List<GamePoolGame> games(int count) => [
        for (var i = 0; i < count; i++)
          GamePoolGame(
            gameId: 'g$i',
            title: 'Game $i',
            owners: [gamePoolOwner('sam', 'Tabletop', name: 'Sam')],
          ),
      ];

      testWidgets('showing the screen reads the game pool, and the count '
          'lands with no page visit', (tester) async {
        remote.games = games(3);
        await tester.pumpWidget(withRealEntry());
        await settleWith(tester);

        expect(remote.reads, [_id]);
        expect(find.text('3 games'), findsOneWidget);
        expect(find.text('Not loaded yet'), findsNothing);
      });

      testWidgets('a failed read keeps the cached count and says it may be '
          'out of date', (tester) async {
        pool.store(_id, games(2));
        remote.error = Exception('offline');
        await tester.pumpWidget(withRealEntry());
        await settleWith(tester);

        expect(remote.reads, [_id]);
        final entry = find.byKey(HouseholdGamesEntry.entryKey);
        expect(
          find.descendant(of: entry, matching: find.text('2 games')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: entry,
            matching: find.text(
              "This may be out of date \u{2014} we couldn't refresh it.",
            ),
          ),
          findsOneWidget,
        );
      });

      testWidgets("reads nothing for a household the server doesn't know yet", (
        tester,
      ) async {
        await tester.pumpWidget(withRealEntry());
        await settleWith(
          tester,
          household: _household(_id).copyWith(isLocalOnly: true),
        );

        expect(find.byKey(HouseholdGamesEntry.entryKey), findsNothing);
        expect(remote.reads, isEmpty);
      });
    });
  });

  group("a member's menu (#480, #483)", () {
    late _MockMemberRemote remote;
    late int refreshes;

    setUpAll(() {
      registerFallbackValue(_member('u-fallback'));
      registerFallbackValue(<HouseholdMember>[]);
      registerFallbackValue(HouseholdRole.householdMember);
    });

    setUp(() {
      remote = _MockMemberRemote();
      refreshes = 0;
      when(() => repository.cacheMember(any())).thenAnswer((_) async {});
      when(() => repository.updateCachedMembers(any()))
          .thenAnswer((_) async {});
      when(() => repository.removeCachedMember(any(), any()))
          .thenAnswer((_) async {});
    });

    Widget withMembers() =>
        harness(members: remote, onMembershipChanged: () async => refreshes++);

    Finder menuOf(String userId) =>
        find.byKey(HouseholdDetailScreen.memberActionsKey(userId));

    Finder outcome() => find.byKey(HouseholdDetailScreen.memberOutcomeKey);

    Finder inOutcome(String text) =>
        find.descendant(of: outcome(), matching: find.text(text));

    /// An owner, looking at Zed, a member.
    Future<void> settleAsOwner(WidgetTester tester, {String? zed = 'Zed'}) =>
        settleWith(
          tester,
          roster: [
            _member('u-me', role: HouseholdRole.householdOwner),
            _member('u-2', displayName: zed),
          ],
        );

    Future<void> choose(WidgetTester tester, String userId, Key item) async {
      await tester.tap(menuOf(userId));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(item));
      await tester.pumpAndSettle();
    }

    Future<void> changeRoleOfZed(WidgetTester tester, HouseholdRole to) async {
      await choose(tester, 'u-2', HouseholdDetailScreen.changeRoleKey);
      await tester.tap(find.byKey(HouseholdDetailScreen.roleOptionKey(to)));
      await tester.pump();
      await tester.tap(find.byKey(HouseholdDetailScreen.roleSaveKey));
      await tester.pumpAndSettle();
    }

    Future<void> removeZed(WidgetTester tester) async {
      await choose(tester, 'u-2', HouseholdDetailScreen.removeKey);
      await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
      await tester.pumpAndSettle();
    }

    /// [removeZed] against a request that has not answered. It cannot settle:
    /// the busy button's spinner animates until the reply lands.
    Future<void> removeZedPending(WidgetTester tester) async {
      await choose(tester, 'u-2', HouseholdDetailScreen.removeKey);
      await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    TextButton saveButton(WidgetTester tester) =>
        tester.widget(find.byKey(HouseholdDetailScreen.roleSaveKey));

    BgeBannerTone toneOf(WidgetTester tester) =>
        tester.widget<BgeInlineBanner>(outcome()).tone;

    testWidgets('an owner gets a menu on every row but their own', (
      tester,
    ) async {
      await tester.pumpWidget(withMembers());
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          // Removed and nothing else: an owner's role changes only through
          // a transfer (#478).
          _member('u-2', role: HouseholdRole.householdOwner),
          _member('u-3', role: HouseholdRole.householdAdmin),
          _member('u-4'),
          _member('u-5', role: HouseholdRole.householdGuest),
        ],
      );

      expect(menuOf('u-me'), findsNothing);
      for (final userId in ['u-2', 'u-3', 'u-4', 'u-5']) {
        expect(menuOf(userId), findsOneWidget, reason: userId);
      }
    });

    testWidgets('rows the viewer may not act on have no menu', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdAdmin),
          _member('u-2', role: HouseholdRole.householdAdmin),
          _member('u-3', role: HouseholdRole.householdOwner),
          _member('u-4'),
          _member('u-5', role: HouseholdRole.householdGuest),
        ],
      );

      for (final userId in ['u-me', 'u-2', 'u-3']) {
        expect(menuOf(userId), findsNothing, reason: userId);
      }
      for (final userId in ['u-4', 'u-5']) {
        expect(menuOf(userId), findsOneWidget, reason: userId);
      }
    });

    testWidgets('a member row keeps its focus when a member above it leaves', (
      tester,
    ) async {
      // Removal is real (#480), so a row can leave while the viewer is on
      // the one below it. The rows are keyed by member (#609), which a
      // multi-child element matches by key, so this pins that key (#549).
      await tester.pumpWidget(withMembers());
      final viewer = _member('u-me', role: HouseholdRole.householdOwner);
      final a = _member('u-a');
      final b = _member('u-b');
      await settleWith(tester, roster: [viewer, a, b]);
      FocusNode focusOf(String userId) => Focus.of(
        tester.element(
          find.descendant(
            of: menuOf(userId),
            matching: find.byIcon(Icons.more_vert),
          ),
        ),
      );
      focusOf('u-b').requestFocus();
      await tester.pump();
      expect(focusOf('u-b').hasPrimaryFocus, isTrue);

      members.add([viewer, b]);
      await tester.pumpAndSettle();

      expect(menuOf('u-a'), findsNothing);
      expect(focusOf('u-b').hasPrimaryFocus, isTrue);
    });

    testWidgets(
      "a member's menu is a control of its own, not part of the row's "
      'label',
      (tester) async {
        await tester.pumpWidget(withMembers());
        await settleAsOwner(tester);

        final row = tester.semantics.find(
          find.byKey(HouseholdDetailScreen.memberKey('u-2')),
        );
        final button = tester.semantics.find(menuOf('u-2'));

        // The row reads as the member's name and role alone. The button's
        // name is its own label, so neither the label nor the tooltip of the
        // row's merged node may carry it.
        final merged = row.getSemanticsData();
        expect(merged.label, contains('Zed'));
        expect(merged.label, isNot(contains('Actions for')));
        expect(merged.tooltip, isNot(contains('Actions for')));
        // The button is a node beside it, a button named for whose menu it
        // opens.
        expect(button.id, isNot(row.id));
        expect(button, isSemantics(label: 'Actions for Zed', isButton: true));
      },
    );

    testWidgets('a member with no name has a menu named for no one', (
      tester,
    ) async {
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester, zed: null);

      expect(
        tester.semantics.find(menuOf('u-2')),
        isSemantics(label: 'Member actions', isButton: true),
      );
    });

    testWidgets('no member client, no menus', (tester) async {
      await tester.pumpWidget(harness());
      await settleAsOwner(tester);

      expect(menuOf('u-2'), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets('a member client without a refresh, no menus', (tester) async {
      // A 404 relies on the refresh to take the member off the list, and
      // the banners promise it.
      await tester.pumpWidget(harness(members: remote));
      await settleAsOwner(tester);

      expect(menuOf('u-2'), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets('a household the server does not know yet has no menus', (
      tester,
    ) async {
      await tester.pumpWidget(withMembers());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          _member('u-2', displayName: 'Zed'),
        ],
      );

      expect(menuOf('u-2'), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets(
      "change role offers the viewer's assignable roles, current one chosen, "
      'Save disabled until it changes',
      (tester) async {
        await tester.pumpWidget(withMembers());
        await settleWith(
          tester,
          roster: [
            _member('u-me', role: HouseholdRole.householdAdmin),
            _member('u-2', displayName: 'Zed'),
          ],
        );

        await choose(tester, 'u-2', HouseholdDetailScreen.changeRoleKey);
        routeNameNode(tester, 'Change role');

        Finder option(HouseholdRole role) =>
            find.byKey(HouseholdDetailScreen.roleOptionKey(role));
        expect(option(HouseholdRole.householdMember), findsOneWidget);
        expect(option(HouseholdRole.householdGuest), findsOneWidget);
        expect(option(HouseholdRole.householdAdmin), findsNothing);
        expect(option(HouseholdRole.householdOwner), findsNothing);
        // Each option says what the role may do.
        expect(find.text('Sees the household and its events.'), findsOneWidget);
        expect(
          tester
              .widget<RadioGroup<HouseholdRole>>(
                find.byType(RadioGroup<HouseholdRole>),
              )
              .groupValue,
          HouseholdRole.householdMember,
        );
        expect(saveButton(tester).onPressed, isNull);

        await tester.tap(option(HouseholdRole.householdGuest));
        await tester.pump();
        expect(saveButton(tester).onPressed, isNotNull);

        await tester.tap(option(HouseholdRole.householdMember));
        await tester.pump();
        expect(saveButton(tester).onPressed, isNull);
      },
    );

    testWidgets('a focused role option is ringed (#758)', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);
      await choose(tester, 'u-2', HouseholdDetailScreen.changeRoleKey);

      expect(
        await keyboardFocusShowsRing(
          tester,
          find
              .descendant(
                of: find.byKey(
                  HouseholdDetailScreen.roleOptionKey(
                    HouseholdRole.householdGuest,
                  ),
                ),
                matching: find.byType(Text),
              )
              .first,
        ),
        isTrue,
      );
    });

    testWidgets('saving a new role sends it', (tester) async {
      when(() => remote.changeRole(any(), any(), any())).thenAnswer(
        (_) async => _member('u-2', role: HouseholdRole.householdGuest),
      );
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await changeRoleOfZed(tester, HouseholdRole.householdGuest);

      // The member's own id, which the route names, not their user id.
      verify(
        () => remote.changeRole(_id, 'm-u-2', HouseholdRole.householdGuest),
      ).called(1);
      expect(inOutcome('Role changed.'), findsOneWidget);
      expect(refreshes, 1);
    });

    testWidgets('remove asks first; cancelling sends nothing', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await choose(tester, 'u-2', HouseholdDetailScreen.removeKey);
      expect(find.text('Remove Zed?'), findsOneWidget);
      routeNameNode(tester, 'Remove Zed?');
      expect(
        find.text('They lose access to the household and its events.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Remove Zed?'), findsNothing);
      verifyNever(() => remote.remove(any(), any()));
      expect(outcome(), findsNothing);
    });

    testWidgets('removing someone with no name asks about "this member"', (
      tester,
    ) async {
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester, zed: null);

      await choose(tester, 'u-2', HouseholdDetailScreen.removeKey);

      expect(find.text('Remove this member?'), findsOneWidget);
      routeNameNode(tester, 'Remove this member?');
    });

    testWidgets('confirming remove sends it and shows the outcome', (
      tester,
    ) async {
      when(() => remote.remove(any(), any()))
          .thenAnswer((_) async => _member('u-2'));
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await removeZed(tester);

      verify(() => remote.remove(_id, 'm-u-2')).called(1);
      expect(inOutcome('Removed from the household.'), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.success);
      expect(refreshes, 1);

      await tester.tap(inOutcome('Dismiss'));
      await tester.pumpAndSettle();

      expect(outcome(), findsNothing);
    });

    testWidgets('a removal counts the invites awaiting approval again, for '
        "the settings button's badge (#1272)", (tester) async {
      // The server revokes a removed member's invites, those awaiting
      // approval among them. A role change leaves them be.
      var awaiting = 2;
      final invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: awaiting);
      when(() => remote.changeRole(any(), any(), any())).thenAnswer(
        (_) async => _member('u-2', role: HouseholdRole.householdGuest),
      );
      when(() => remote.remove(any(), any()))
          .thenAnswer((_) async => _member('u-2'));
      await tester.pumpWidget(
        harness(
          invites: invites,
          onOpenSettings: (_, _) {},
          members: remote,
          onMembershipChanged: () async => refreshes++,
        ),
      );
      await settleAsOwner(tester);
      expect(
        find.byTooltip('$_settingsCopy, 2 awaiting approval'),
        findsOneWidget,
      );

      await changeRoleOfZed(tester, HouseholdRole.householdGuest);
      expect(invites.calls, hasLength(1));

      awaiting = 1;
      await removeZed(tester);

      expect(invites.calls, hasLength(2));
      expect(
        find.byTooltip('$_settingsCopy, 1 awaiting approval'),
        findsOneWidget,
      );
    });

    /// Both sides of Zed's taking over the household from the viewer.
    HouseholdOwnershipTransfer zedTakesOver() => (
      owner: _member(
        'u-2',
        role: HouseholdRole.householdOwner,
        displayName: 'Zed',
      ),
      previousOwner: _member('u-me', role: HouseholdRole.householdAdmin),
    );

    testWidgets('an owner is offered Make owner on a member, and not on '
        'another owner', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          _member('u-2', displayName: 'Zed'),
          _member('u-3', role: HouseholdRole.householdOwner),
        ],
      );

      await tester.tap(menuOf('u-2'));
      await tester.pumpAndSettle();
      final makeOwner = find.byKey(HouseholdDetailScreen.makeOwnerKey);
      expect(makeOwner, findsOneWidget);
      // After Remove.
      expect(
        tester.getTopLeft(makeOwner).dy,
        greaterThan(
          tester.getTopLeft(find.byKey(HouseholdDetailScreen.removeKey)).dy,
        ),
      );
      await tester.tap(menuOf('u-2'));
      await tester.pumpAndSettle();

      await tester.tap(menuOf('u-3'));
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.removeKey), findsOneWidget);
      expect(makeOwner, findsNothing);
    });

    testWidgets('an admin is never offered Make owner', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdAdmin),
          _member('u-2', displayName: 'Zed'),
        ],
      );

      await tester.tap(menuOf('u-2'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.removeKey), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.makeOwnerKey), findsNothing);
    });

    testWidgets('Make owner confirms, then sends the transfer', (tester) async {
      when(() => remote.transferOwnership(any(), any()))
          .thenAnswer((_) async => zedTakesOver());
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await choose(tester, 'u-2', HouseholdDetailScreen.makeOwnerKey);

      expect(find.text('Make Zed the owner?'), findsOneWidget);
      routeNameNode(tester, 'Make Zed the owner?');
      expect(
        find.text("You'll stop being an owner and become an admin."),
        findsOneWidget,
      );
      verifyNever(() => remote.transferOwnership(any(), any()));
      final confirm = find.byKey(HouseholdDetailScreen.makeOwnerConfirmKey);
      // A plain button: the viewer stays on, as an admin.
      expect(tester.widget<TextButton>(confirm).style, isNull);

      await tester.tap(confirm);
      await tester.pumpAndSettle();

      // The member's own id, which the route names, not their user id.
      verify(() => remote.transferOwnership(_id, 'm-u-2')).called(1);
      expect(
        inOutcome("Ownership handed over. You're now an admin."),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.success);
      expect(refreshes, 1);
    });

    testWidgets('cancelling Make owner sends nothing', (tester) async {
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester, zed: null);

      await choose(tester, 'u-2', HouseholdDetailScreen.makeOwnerKey);
      // Unnamed, so it asks about "this member".
      expect(find.text('Make this member the owner?'), findsOneWidget);
      routeNameNode(tester, 'Make this member the owner?');

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Make this member the owner?'), findsNothing);
      verifyNever(() => remote.transferOwnership(any(), any()));
      expect(outcome(), findsNothing);
    });

    testWidgets('the Make owner confirmation fits at 320dp and 2.0 text', (
      tester,
    ) async {
      useViewSize(tester, const Size(320, 640));
      await tester.pumpWidget(
        harness(
          textScaler: const TextScaler.linear(2),
          members: remote,
          onMembershipChanged: () async => refreshes++,
        ),
      );
      await settleAsOwner(
        tester,
        zed: 'Maximiliana Theodora Wolfeschlegelsteinhausen-Bergdorff',
      );

      await choose(tester, 'u-2', HouseholdDetailScreen.makeOwnerKey);

      expect(tester.takeException(), isNull);
      expect(
        find.text(
          'Make Maximiliana Theodora Wolfeschlegelsteinhausen-Bergdorff the '
          'owner?',
        ),
        findsOneWidget,
      );
      // The dialog scrolls rather than pushing its buttons off the screen.
      await tester.ensureVisible(
        find.byKey(HouseholdDetailScreen.makeOwnerConfirmKey),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(HouseholdDetailScreen.makeOwnerConfirmKey).hitTestable(),
        findsOneWidget,
      );
    });

    FocusNode menuFocus(WidgetTester tester, String userId) =>
        tester.widget<IconButton>(menuOf(userId)).focusNode!;

    testWidgets("a busy member's menu is enabled but inert", (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await removeZedPending(tester);

      // Enabled so it can hold focus (#607); a press does nothing.
      expect(tester.widget<IconButton>(menuOf('u-2')).onPressed, isNotNull);

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();

      expect(tester.widget<IconButton>(menuOf('u-2')).onPressed, isNotNull);
    });

    testWidgets('the member menu keeps focus while its write runs', (
      tester,
    ) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await removeZedPending(tester);

      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();

      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);
    });

    testWidgets('from the keyboard alone, focus is on the member menu while '
        'its write runs and after', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      Future<void> key(LogicalKeyboardKey k) async {
        await tester.sendKeyEvent(k);
        // A menu item's onPressed runs after the frame, so two pumps.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await key(LogicalKeyboardKey.enter);
      // The first arrow lands on Change role, the second on Remove.
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.enter);
      expect(
        find.byKey(HouseholdDetailScreen.removeConfirmKey),
        findsOneWidget,
      );
      // The first Tab lands on Cancel, the second on the confirm button.
      await key(LogicalKeyboardKey.tab);
      await key(LogicalKeyboardKey.tab);
      await key(LogicalKeyboardKey.enter);

      expect(find.byKey(HouseholdDetailScreen.removeConfirmKey), findsNothing);
      // The write is running: the menu shows its busy spinner.
      expect(
        find.descendant(
          of: menuOf('u-2'),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();

      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);
    });

    testWidgets('Enter held through a member write opens nothing when the '
        'write ends', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);
      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await removeZedPending(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();
      // Each repeat would open or close the menu.
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.removeKey), findsNothing);
      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);
    });

    testWidgets('a press on a busy member menu opens nothing', (tester) async {
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);
      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await removeZedPending(tester);

      await tester.tap(menuOf('u-2'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byKey(HouseholdDetailScreen.removeKey), findsNothing);
      expect(menuFocus(tester, 'u-2').hasFocus, isTrue);

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();
    });

    testWidgets('a busy member menu reads as in progress, then as the '
        'menu again', (tester) async {
      final handle = tester.ensureSemantics();
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final restMatcher = matchesSemantics(
        label: 'Actions for Zed',
        isButton: true,
        isFocusable: true,
        isFocused: true,
        hasEnabledState: true,
        isEnabled: true,
        hasExpandedState: true,
        hasTapAction: true,
        hasFocusAction: true,
      );
      final rest = tester.getSemantics(menuOf('u-2'));
      expect(rest, restMatcher);

      await removeZedPending(tester);
      await tester.pump(const Duration(milliseconds: 100));

      final busy = tester.getSemantics(menuOf('u-2'));
      expect(
        busy,
        matchesSemantics(
          label: 'Updating Zed\u{2026}',
          isButton: true,
          isFocusable: true,
          isFocused: true,
          hasEnabledState: true,
          hasExpandedState: true,
          hasFocusAction: true,
        ),
      );
      // One node through the write, so a screen reader's cursor stays put.
      expect(busy.id, rest.id);

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();

      final after = tester.getSemantics(menuOf('u-2'));
      expect(after, restMatcher);
      expect(after.id, rest.id);
      handle.dispose();
    });

    testWidgets('on iOS the busy member menu offers no focus action', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final reply = Completer<HouseholdMember>();
      when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);
      menuFocus(tester, 'u-2').requestFocus();
      await tester.pump();
      await removeZedPending(tester);
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester.getSemantics(menuOf('u-2')),
        matchesSemantics(
          label: 'Updating Zed\u{2026}',
          isButton: true,
          isFocusable: true,
          isFocused: true,
          hasEnabledState: true,
          hasExpandedState: true,
        ),
      );

      reply.complete(_member('u-2'));
      await tester.pumpAndSettle();
      handle.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a member already gone: a removal holds, so it reads as done; '
        'a role change did not happen, so it warns', (tester) async {
      const gone = HouseholdMemberRefusedException('gone', statusCode: 404);
      when(() => remote.remove(any(), any())).thenThrow(gone);
      when(() => remote.changeRole(any(), any(), any())).thenThrow(gone);
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await removeZed(tester);
      expect(
        inOutcome(
          'They had already left the household, or it no longer exists.',
        ),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.success);

      await changeRoleOfZed(tester, HouseholdRole.householdGuest);
      expect(
        inOutcome(
          'That member is no longer in the household, or it no longer exists.',
        ),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.warning);
    });

    testWidgets('a refusal warns and a failure is an error', (tester) async {
      when(
        () => remote.changeRole(any(), any(), any()),
      ).thenThrow(const HouseholdMemberRefusedException('no', statusCode: 409));
      when(() => remote.remove(any(), any()))
          .thenThrow(const HouseholdMemberTransientException('down'));
      await tester.pumpWidget(withMembers());
      await settleAsOwner(tester);

      await changeRoleOfZed(tester, HouseholdRole.householdGuest);
      expect(toneOf(tester), BgeBannerTone.warning);

      await removeZed(tester);
      expect(
        inOutcome("Couldn't reach the server. Try again."),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.error);
    });

    group('offline (#49)', () {
      late ValueNotifier<bool> offline;

      setUp(() => offline = ValueNotifier(true));

      tearDown(() => offline.dispose());

      Widget whileOffline() => harness(
        members: remote,
        onMembershipChanged: () async => refreshes++,
        offline: offline,
      );

      testWidgets('Change role and Remove are disabled and say why', (
        tester,
      ) async {
        await tester.pumpWidget(whileOffline());
        await settleAsOwner(tester);

        // The menu opens offline, so its items can be read.
        await tester.tap(menuOf('u-2'));
        await tester.pumpAndSettle();

        for (final (key, label) in [
          (HouseholdDetailScreen.changeRoleKey, 'Change role'),
          (HouseholdDetailScreen.removeKey, 'Remove from household'),
        ]) {
          expect(
            tester.widget<MenuItemButton>(find.byKey(key)).onPressed,
            isNull,
          );
          expect(
            tester.getSemantics(find.byKey(key)),
            matchesSemantics(
              label: '$label\n$_onlineOnlyCopy',
              hasEnabledState: true,
            ),
          );
        }

        offline.value = false;
        await tester.pumpAndSettle();

        for (final key in [
          HouseholdDetailScreen.changeRoleKey,
          HouseholdDetailScreen.removeKey,
        ]) {
          expect(
            tester.widget<MenuItemButton>(find.byKey(key)).onPressed,
            isNotNull,
          );
        }
        expect(find.text(_onlineOnlyCopy), findsNothing);
      });

      testWidgets('Make owner is disabled offline, with the reason', (
        tester,
      ) async {
        await tester.pumpWidget(whileOffline());
        await settleAsOwner(tester);

        await tester.tap(menuOf('u-2'));
        await tester.pumpAndSettle();

        final makeOwner = find.byKey(HouseholdDetailScreen.makeOwnerKey);
        expect(tester.widget<MenuItemButton>(makeOwner).onPressed, isNull);
        expect(
          tester.getSemantics(makeOwner),
          matchesSemantics(
            label: 'Make owner\n$_onlineOnlyCopy',
            hasEnabledState: true,
          ),
        );

        offline.value = false;
        await tester.pumpAndSettle();

        expect(tester.widget<MenuItemButton>(makeOwner).onPressed, isNotNull);
        expect(find.text(_onlineOnlyCopy), findsNothing);
      });

      testWidgets('the menu button stays enabled, and a menu open as the '
          'connection drops closes', (tester) async {
        offline.value = false;
        await tester.pumpWidget(whileOffline());
        await settleAsOwner(tester);
        await tester.tap(menuOf('u-2'));
        await tester.pumpAndSettle();
        expect(find.byKey(HouseholdDetailScreen.removeKey), findsOneWidget);

        offline.value = true;
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(HouseholdDetailScreen.removeKey), findsNothing);
        expect(tester.widget<IconButton>(menuOf('u-2')).onPressed, isNotNull);
      });
    });

    group("focus after a member's control goes (#478)", () {
      final owner = _member('u-me', role: HouseholdRole.householdOwner);
      final zed = _member('u-2', displayName: 'Zed');

      Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        // A menu item's onPressed runs after the frame, so two pumps.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      /// Tabs down the page to [userId]'s menu button, as a keyboard user
      /// would, so focus is in traditional highlight mode.
      Future<void> tabTo(WidgetTester tester, String userId) async {
        for (var i = 0; i < 5; i++) {
          if (menuFocus(tester, userId).hasPrimaryFocus) return;
          await press(tester, LogicalKeyboardKey.tab);
        }
        expect(menuFocus(tester, userId).hasPrimaryFocus, isTrue);
      }

      /// From the keyboard alone: opens [userId]'s menu, moves [down] items
      /// into it, and confirms the dialog that item opens.
      ///
      /// [userId]'s row must be the last. Opening the menu leaves focus on
      /// its button, and from there an arrow moves to whatever is nearest
      /// below: a row under it puts the first arrow on that row's menu.
      Future<void> confirmFromKeyboard(
        WidgetTester tester,
        String userId, {
        required int down,
      }) async {
        await tabTo(tester, userId);
        await press(tester, LogicalKeyboardKey.enter);
        for (var i = 0; i < down; i++) {
          await press(tester, LogicalKeyboardKey.arrowDown);
        }
        await press(tester, LogicalKeyboardKey.enter);
        // The first Tab lands on Cancel, the second on the confirm button.
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, LogicalKeyboardKey.enter);
      }

      // The menu lists Change role, Remove, then Make owner.
      const toRemove = 2;
      const toMakeOwner = 3;

      final dismiss = find.byKey(HouseholdDetailScreen.memberOutcomeDismissKey);
      final count = find.byKey(HouseholdDetailScreen.memberCountKey);

      void expectFocusOnDismiss(WidgetTester tester) {
        expect(
          FocusManager.instance.primaryFocus,
          same(tester.widget<TextButton>(dismiss).focusNode),
        );
        expect(
          tester.getSemantics(dismiss),
          isSemantics(label: 'Dismiss', isButton: true, isFocused: true),
        );
      }

      testWidgets('after a transfer, focus moves to the outcome banner '
          'Dismiss', (tester) async {
        when(() => remote.transferOwnership(any(), any()))
            .thenAnswer((_) async => zedTakesOver());
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);

        await confirmFromKeyboard(tester, 'u-2', down: toMakeOwner);
        await tester.pumpAndSettle();
        expect(
          inOutcome("Ownership handed over. You're now an admin."),
          findsOneWidget,
        );
        // Until the roster says otherwise, the menu stays, and so does focus.
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // The viewer is an admin now, with nothing to do to the new owner.
        final answer = zedTakesOver();
        members.add([answer.previousOwner, answer.owner]);
        await tester.pumpAndSettle();

        expect(menuOf('u-2'), findsNothing);
        expectFocusOnDismiss(tester);
      });

      testWidgets('after a removal, focus moves to Dismiss when the row goes '
          'after the outcome', (tester) async {
        when(() => remote.remove(any(), any())).thenAnswer((_) async => zed);
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);

        await confirmFromKeyboard(tester, 'u-2', down: toRemove);
        await tester.pumpAndSettle();
        expect(inOutcome('Removed from the household.'), findsOneWidget);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        members.add([owner]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(HouseholdDetailScreen.memberKey('u-2')),
          findsNothing,
        );
        expectFocusOnDismiss(tester);
      });

      testWidgets('after a removal, focus moves to Dismiss when the row goes '
          'before the outcome', (tester) async {
        final reply = Completer<HouseholdMember>();
        when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);

        await confirmFromKeyboard(tester, 'u-2', down: toRemove);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // The roster drops Zed while the request is still on its way.
        members.add([owner]);
        await tester.pumpAndSettle();
        expect(
          find.byKey(HouseholdDetailScreen.memberKey('u-2')),
          findsNothing,
        );
        expect(outcome(), findsNothing);

        reply.complete(zed);
        await tester.pumpAndSettle();

        expect(inOutcome('Removed from the household.'), findsOneWidget);
        expectFocusOnDismiss(tester);
      });

      testWidgets('after a transfer, focus moves to Dismiss when the roster '
          'changes before the outcome', (tester) async {
        final reply = Completer<HouseholdOwnershipTransfer>();
        when(() => remote.transferOwnership(any(), any()))
            .thenAnswer((_) => reply.future);
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);

        await confirmFromKeyboard(tester, 'u-2', down: toMakeOwner);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // The roster has Zed as the owner while the request is still on its
        // way, so the viewer, an admin now, has no menu on him.
        final answer = zedTakesOver();
        members.add([answer.previousOwner, answer.owner]);
        await tester.pumpAndSettle();
        expect(menuOf('u-2'), findsNothing);
        expect(outcome(), findsNothing);

        reply.complete(answer);
        await tester.pumpAndSettle();

        expect(
          inOutcome("Ownership handed over. You're now an admin."),
          findsOneWidget,
        );
        expectFocusOnDismiss(tester);
      });

      testWidgets('after a removal, focus moves to Dismiss when the row goes '
          "before the outcome, past another member's menu", (tester) async {
        // Amy's menu comes first, so the keyboard passes it on the way to
        // Zed's. Left to the framework, focus falls back to it when Zed's
        // menu goes.
        final reply = Completer<HouseholdMember>();
        when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
        final amy = _member('u-3', displayName: 'Amy');
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, amy, zed]);

        await press(tester, LogicalKeyboardKey.tab);
        expect(menuFocus(tester, 'u-3').hasPrimaryFocus, isTrue);
        await confirmFromKeyboard(tester, 'u-2', down: toRemove);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        members.add([owner, amy]);
        await tester.pumpAndSettle();
        // Held on the page while the request is on its way, not fallen back
        // to Amy's menu, which would keep the outcome from taking it.
        expect(menuFocus(tester, 'u-3').hasFocus, isFalse);
        expect(
          FocusManager.instance.primaryFocus,
          same(FocusScope.of(tester.element(count))),
        );

        reply.complete(zed);
        await tester.pumpAndSettle();

        expectFocusOnDismiss(tester);
      });

      testWidgets('a row removed by a hydrate, with no banner, hands focus to '
          'the member count', (tester) async {
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);
        await tabTo(tester, 'u-2');

        members.add([owner]);
        await tester.pumpAndSettle();

        expect(outcome(), findsNothing);
        expect(
          FocusManager.instance.primaryFocus,
          same(Focus.of(tester.element(count))),
        );
        expect(
          tester.getSemantics(count),
          isSemantics(label: '1 member', isHeader: true, isFocused: true),
        );
        expect(
          headingNode(tester, '1 member', level: 2).flagsCollection.isFocused,
          Tristate.isTrue,
        );
      });

      testWidgets('focus the user has moved elsewhere is left alone', (
        tester,
      ) async {
        final reply = Completer<HouseholdMember>();
        when(() => remote.remove(any(), any())).thenAnswer((_) => reply.future);
        final amy = _member('u-3', displayName: 'Amy');
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, amy, zed]);

        await confirmFromKeyboard(tester, 'u-2', down: toRemove);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);
        members.add([owner, amy]);
        await tester.pumpAndSettle();
        // The user moves on to Amy's menu while the removal is on its way.
        await press(tester, LogicalKeyboardKey.tab);
        expect(menuFocus(tester, 'u-3').hasPrimaryFocus, isTrue);

        reply.complete(zed);
        await tester.pumpAndSettle();

        expect(inOutcome('Removed from the household.'), findsOneWidget);
        expect(menuFocus(tester, 'u-3').hasPrimaryFocus, isTrue);
      });

      testWidgets('a role change keeps focus on its menu button', (
        tester,
      ) async {
        final guest = _member(
          'u-2',
          role: HouseholdRole.householdGuest,
          displayName: 'Zed',
        );
        when(() => remote.changeRole(any(), any(), any()))
            .thenAnswer((_) async => guest);
        await tester.pumpWidget(withMembers());
        await settleWith(tester, roster: [owner, zed]);

        await tabTo(tester, 'u-2');
        await press(tester, LogicalKeyboardKey.enter);
        await press(tester, LogicalKeyboardKey.arrowDown);
        await press(tester, LogicalKeyboardKey.enter);
        await tester.tap(
          find.byKey(
            HouseholdDetailScreen.roleOptionKey(HouseholdRole.householdGuest),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(HouseholdDetailScreen.roleSaveKey));
        await tester.pumpAndSettle();
        expect(inOutcome('Role changed.'), findsOneWidget);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // A guest still has a menu, so nothing is handed on.
        members.add([owner, guest]);
        await tester.pumpAndSettle();

        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);
      });

      group("the outcome banner's Dismiss (#742)", () {
        /// Removes Zed and lets the roster drop his row, which sends focus
        /// to the banner's Dismiss.
        Future<void> focusDismiss(
          WidgetTester tester, {
          HouseholdMember? alsoListed,
        }) async {
          when(() => remote.remove(any(), any())).thenAnswer((_) async => zed);
          await tester.pumpWidget(withMembers());
          await settleWith(
            tester,
            roster: [owner, ?alsoListed, zed],
          );
          await confirmFromKeyboard(tester, 'u-2', down: toRemove);
          await tester.pumpAndSettle();
          members.add([owner, ?alsoListed]);
          await tester.pumpAndSettle();
          expectFocusOnDismiss(tester);
        }

        /// What Enter on the Dismiss does, without the pump that follows a
        /// key event, so that the test can act before the frame.
        void pressDismiss(WidgetTester tester) =>
            tester.widget<TextButton>(dismiss).onPressed!();

        void expectFocusOnCount(WidgetTester tester) {
          expect(outcome(), findsNothing);
          expect(
            FocusManager.instance.primaryFocus,
            same(Focus.of(tester.element(count))),
          );
          expect(
            tester.getSemantics(count),
            isSemantics(label: '1 member', isHeader: true, isFocused: true),
          );
          expect(
            headingNode(tester, '1 member', level: 2).flagsCollection.isFocused,
            Tristate.isTrue,
          );
        }

        testWidgets('pressed from the keyboard, it hands focus to the member '
            'count', (tester) async {
          await focusDismiss(tester);

          await press(tester, LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();

          expectFocusOnCount(tester);
        });

        testWidgets('pressed with Space, it hands focus to the member count', (
          tester,
        ) async {
          await focusDismiss(tester);

          await press(tester, LogicalKeyboardKey.space);
          await tester.pumpAndSettle();

          expectFocusOnCount(tester);
        });

        for (final (strategy, shown) in [
          (FocusHighlightStrategy.alwaysTraditional, true),
          (FocusHighlightStrategy.alwaysTouch, false),
        ]) {
          testWidgets('under ${strategy.name}, a member count out of view is '
              '${shown ? 'brought into view' : 'left there'}', (tester) async {
            await focusDismiss(tester);
            FocusManager.instance.highlightStrategy = strategy;
            addTearDown(
              () => FocusManager.instance.highlightStrategy =
                  FocusHighlightStrategy.automatic,
            );
            tester.view
              ..devicePixelRatio = 1
              ..physicalSize = const Size(400, 200);
            addTearDown(tester.view.reset);
            await tester.pumpAndSettle();
            final page = find.byType(Scrollable).first;
            final position = tester.state<ScrollableState>(page).position;
            position.jumpTo(
              position.pixels +
                  tester.getRect(count).bottom -
                  tester.getRect(page).top,
            );
            await tester.pump();
            final before = position.pixels;
            expect(
              tester.getRect(count).bottom,
              lessThanOrEqualTo(tester.getRect(page).top),
            );

            await press(tester, LogicalKeyboardKey.enter);
            await tester.pumpAndSettle();

            expectFocusOnCount(tester);
            if (shown) {
              expect(
                tester.getRect(count).top,
                greaterThanOrEqualTo(tester.getRect(page).top),
              );
              expect(
                tester.getRect(count).bottom,
                lessThanOrEqualTo(tester.getRect(page).bottom),
              );
            } else {
              expect(position.pixels, before);
            }
          });
        }

        testWidgets('pressed by a screen reader while focus is elsewhere, it '
            'moves nothing', (tester) async {
          await tester.pumpWidget(withMembers());
          await settleWith(tester, roster: [owner, zed]);
          when(() => remote.remove(any(), any())).thenAnswer((_) async => zed);
          await confirmFromKeyboard(tester, 'u-2', down: toRemove);
          await tester.pumpAndSettle();
          expect(inOutcome('Removed from the household.'), findsOneWidget);
          // The menu is still listed, so focus is still on its button, not
          // on Dismiss.
          expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

          // A screen reader's tap moves no keyboard focus.
          tester.semantics.tap(find.semantics.byLabel('Dismiss'));
          await tester.pumpAndSettle();

          expect(outcome(), findsNothing);
          expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);
        });

        testWidgets('pressed with focus on nothing, it hands none on', (
          tester,
        ) async {
          when(() => remote.remove(any(), any())).thenAnswer((_) async => zed);
          await tester.pumpWidget(withMembers());
          await settleWith(tester, roster: [owner, zed]);
          await confirmFromKeyboard(tester, 'u-2', down: toRemove);
          await tester.pumpAndSettle();
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pump();
          final before = FocusManager.instance.primaryFocus;
          expect(before, isA<FocusScopeNode>());

          tester.semantics.tap(find.semantics.byLabel('Dismiss'));
          await tester.pumpAndSettle();

          expect(outcome(), findsNothing);
          expect(FocusManager.instance.primaryFocus, same(before));
        });

        testWidgets('focus the user moves before the frame that takes the '
            'banner away stays where they put it', (tester) async {
          final amy = _member('u-3', displayName: 'Amy');
          await focusDismiss(tester, alsoListed: amy);

          pressDismiss(tester);
          menuFocus(tester, 'u-3').requestFocus();
          await tester.pumpAndSettle();

          expect(outcome(), findsNothing);
          expect(menuFocus(tester, 'u-3').hasPrimaryFocus, isTrue);
        });

        testWidgets("another member's answer that keeps the banner up keeps "
            'focus on its Dismiss', (tester) async {
          // Amy's removal is on its way while Zed's answers.
          final amyReply = Completer<HouseholdMember>();
          final amy = _member('u-3', displayName: 'Amy');
          when(() => remote.remove(any(), 'm-u-3'))
              .thenAnswer((_) => amyReply.future);
          when(() => remote.remove(any(), 'm-u-2'))
              .thenAnswer((_) async => zed);
          await tester.pumpWidget(withMembers());
          await settleWith(tester, roster: [owner, amy, zed]);
          await choose(tester, 'u-3', HouseholdDetailScreen.removeKey);
          await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          // Amy's spinner keeps the page from settling.
          await tester.tap(menuOf('u-2'));
          await tester.pump(const Duration(milliseconds: 500));
          await tester.tap(find.byKey(HouseholdDetailScreen.removeKey));
          // A menu item's onPressed runs after the frame.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(inOutcome('Removed from the household.'), findsOneWidget);
          tester.widget<TextButton>(dismiss).focusNode!.requestFocus();
          await tester.pump();
          expectFocusOnDismiss(tester);

          // Amy's answer lands in the turn of the press, so the bloc's two
          // states reach one build: the banner stays, with Amy's outcome.
          // It fails, so that its message isn't Zed's.
          pressDismiss(tester);
          amyReply.completeError(
            const HouseholdMemberTransientException('down'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));

          expect(inOutcome('Removed from the household.'), findsNothing);
          expect(
            inOutcome("Couldn't reach the server. Try again."),
            findsOneWidget,
          );
          expectFocusOnDismiss(tester);
        });
      });
    });

    group("focus on a member's menu while the page is held (#478)", () {
      testWidgets('stays on the menu, not the member count, once a leave is '
          'accepted', (tester) async {
        final departures = HouseholdDepartures();
        addTearDown(departures.dispose);
        final coOwner = _member(
          'u-2',
          role: HouseholdRole.householdOwner,
          displayName: 'Zed',
        );
        await tester.pumpWidget(
          harness(
            departures: departures,
            members: remote,
            onMembershipChanged: () async => refreshes++,
          ),
        );
        await settleWith(
          tester,
          roster: [
            _member('u-me', role: HouseholdRole.householdOwner),
            coOwner,
          ],
        );

        // From the keyboard, onto Zed's menu.
        for (
          var i = 0;
          i < 5 && !menuFocus(tester, 'u-2').hasPrimaryFocus;
          i++
        ) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // The settings screen's Leave is accepted, which holds the household
        // (#1272). The cache write then drops the viewer, which takes every
        // menu away from what the bloc now holds, while the page still draws
        // them.
        departures.hold(_id);
        members.add([coOwner]);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        final count = find.byKey(HouseholdDetailScreen.memberCountKey);
        expect(Focus.of(tester.element(count)).hasFocus, isFalse);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // The membership gate then hides the household: still held.
        households.add(const []);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('Sunday Crew'), findsOneWidget);
        expect(Focus.of(tester.element(count)).hasFocus, isFalse);
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);
      });

      testWidgets('let go without a departure, focus on a menu the roster '
          'has dropped moves to the member count', (tester) async {
        final departures = HouseholdDepartures();
        addTearDown(departures.dispose);
        final owner = _member('u-me', role: HouseholdRole.householdOwner);
        await tester.pumpWidget(
          harness(
            departures: departures,
            members: remote,
            onMembershipChanged: () async => refreshes++,
          ),
        );
        await settleWith(
          tester,
          roster: [
            owner,
            _member('u-2', displayName: 'Zed'),
          ],
        );

        for (
          var i = 0;
          i < 5 && !menuFocus(tester, 'u-2').hasPrimaryFocus;
          i++
        ) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // Zed goes while the household is held, which the page neither
        // draws nor acts on.
        departures.hold(_id);
        members.add([owner]);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(menuFocus(tester, 'u-2').hasPrimaryFocus, isTrue);

        // Let go, as the settings screen does when it goes without a
        // departure: the page draws the roster as it is now, and hands
        // focus on as it would have.
        departures.release(_id);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        final count = find.byKey(HouseholdDetailScreen.memberCountKey);
        expect(find.text('1 member'), findsOneWidget);
        expect(Focus.of(tester.element(count)).hasPrimaryFocus, isTrue);
      });
    });
  });

  group('what the page keeps (#1272)', () {
    testWidgets('the page shows the roster, Events with New event, and Games, '
        'and no Edit, invites, Invite, sharing or Leave', (tester) async {
      const eventsKey = Key('events');
      const gamesKey = Key('games');
      final invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
      await tester.pumpWidget(
        harness(
          onBack: (_) {},
          invites: invites,
          onOpenSettings: (_, _) {},
          onNewEvent: (_, _) {},
          eventsSection: (_, _) =>
              const Placeholder(key: eventsKey, fallbackHeight: 40),
          gamesEntry: (_, _) =>
              const Placeholder(key: gamesKey, fallbackHeight: 40),
          members: _MockMemberRemote(),
          onMembershipChanged: () async {},
        ),
      );
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          _member('u-2', displayName: 'Zed'),
        ],
      );

      // What stays, from the top down.
      final kept = [
        find.byKey(HouseholdDetailScreen.memberCountKey),
        find.byKey(HouseholdDetailScreen.memberKey('u-me')),
        find.byKey(HouseholdDetailScreen.memberKey('u-2')),
        find.byKey(HouseholdDetailScreen.roleKey),
        find.byKey(HouseholdDetailScreen.eventsHeadingKey),
        find.byKey(eventsKey),
        find.byKey(gamesKey),
        find.byKey(HouseholdDetailScreen.newEventKey),
      ];
      var above = double.negativeInfinity;
      for (final finder in kept) {
        expect(finder, findsOneWidget, reason: '$finder');
        final top = tester.getTopLeft(finder).dy;
        expect(top, greaterThan(above), reason: '$finder');
        above = top;
      }
      expect(
        find.byKey(HouseholdDetailScreen.memberActionsKey('u-2')),
        findsOneWidget,
      );

      // What has gone to the settings screen, for an owner...
      void expectNoneOfTheMoved() {
        for (final copy in [
          'Edit household',
          'Invites',
          'Invite someone',
          'Your sharing',
          'Danger zone',
          'Leave household',
        ]) {
          expect(find.text(copy), findsNothing, reason: copy);
          expect(find.byTooltip(copy), findsNothing, reason: copy);
        }
        expect(find.textContaining('awaiting approval'), findsNothing);
        for (final key in [
          HouseholdSettingsScreen.editKey,
          HouseholdSettingsScreen.invitesKey,
          HouseholdSettingsScreen.inviteKey,
          HouseholdSettingsScreen.sharingHeadingKey,
          HouseholdSettingsScreen.dangerZoneKey,
          HouseholdSettingsScreen.leaveKey,
        ]) {
          expect(find.byKey(key), findsNothing, reason: '$key');
        }
      }

      expectNoneOfTheMoved();

      // ...and for a member who may invite, who had the Invite row.
      await settleWith(
        tester,
        household: _household(_id).copyWith(
          settings: const HouseholdSettings(
            memberInvitePolicy: MemberInvitePolicy.direct,
          ),
        ),
        roster: [
          _member('u-me'),
          _member(
            'u-2',
            role: HouseholdRole.householdOwner,
            displayName: 'Zed',
          ),
        ],
      );
      expect(find.byKey(HouseholdDetailScreen.newEventKey), findsOneWidget);
      expectNoneOfTheMoved();
    });
  });

  group('the settings button (#1272)', () {
    late FakeHouseholdInviteRemote invites;
    late List<String> opened;

    final settings = find.byKey(HouseholdDetailScreen.settingsKey);
    final badge = find.descendant(of: settings, matching: find.byType(Badge));
    final owner = _member('u-me', role: HouseholdRole.householdOwner);

    setUp(() {
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
      opened = [];
    });

    Widget withSettings({
      bool withInvites = true,
      HouseholdMemberRemoteDataSource? members,
      TextScaler? textScaler,
    }) => harness(
      textScaler: textScaler,
      invites: withInvites ? invites : null,
      onOpenSettings: (_, householdId) => opened.add(householdId),
      members: members,
      onMembershipChanged: members == null ? null : () async {},
    );

    /// The button's node, named [name]: its tooltip is its name, and the
    /// badge's digits add nothing to it.
    void expectNamed(WidgetTester tester, String name) {
      expect(find.byTooltip(name), findsOneWidget);
      final node = tester.getSemantics(settings);
      expect(
        node,
        isSemantics(
          tooltip: name,
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(node.label, isEmpty);
    }

    testWidgets('every role sees the settings button, and it opens '
        'onOpenSettings', (tester) async {
      await tester.pumpWidget(withSettings(withInvites: false));

      for (final role in [...HouseholdRole.values, null]) {
        opened.clear();
        await settleWith(tester, roster: [_member('u-me', role: role)]);

        expect(settings, findsOneWidget, reason: '$role');
        expect(
          find.descendant(
            of: settings,
            matching: find.byIcon(Icons.settings_outlined),
          ),
          findsOneWidget,
          reason: '$role',
        );
        expectNamed(tester, _settingsCopy);

        await tester.tap(settings);
        await tester.pump();
        expect(opened, [_id], reason: '$role');
      }
    });

    testWidgets('the settings button is not for a household the server does '
        'not know yet', (tester) async {
      await tester.pumpWidget(withSettings());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
        roster: [owner],
      );

      expect(settings, findsNothing);
      expect(find.byTooltip(_settingsCopy), findsNothing);
      // Nor is its count read.
      expect(invites.calls, isEmpty);
    });

    testWidgets('no onOpenSettings, no settings button', (tester) async {
      await tester.pumpWidget(harness(invites: invites));
      await settleWith(tester, roster: [owner]);

      expect(settings, findsNothing);
      expect(invites.calls, isEmpty);
    });

    testWidgets('an owner with two invites awaiting approval sees a badge '
        "reading 2, and the button's name says so", (tester) async {
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);

      expect(
        find.descendant(of: badge, matching: find.text('2')),
        findsOneWidget,
      );
      expectNamed(tester, '$_settingsCopy, 2 awaiting approval');
      // Read as the settings screen's invites entry reads it: one row asked
      // for, and the page's total taken.
      expect(invites.calls, [
        'fetchHouseholdInvites($_id, awaitingApproval, 1, 1)',
      ]);

      await tester.tap(settings);
      await tester.pump();
      expect(opened, [_id]);
    });

    testWidgets('an admin sees the badge too, and one invite reads in the '
        'singular', (tester) async {
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: 1);
      await tester.pumpWidget(withSettings());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdAdmin)],
      );

      expect(
        find.descendant(of: badge, matching: find.text('1')),
        findsOneWidget,
      );
      expectNamed(tester, '$_settingsCopy, 1 awaiting approval');
    });

    testWidgets('the button keeps its focus when the viewer gains or loses '
        'the invites', (tester) async {
      FocusNode buttonFocus() =>
          Focus.of(tester.element(find.byIcon(Icons.settings_outlined)));

      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);
      final focus = buttonFocus()..requestFocus();
      await tester.pump();
      expect(focus.hasPrimaryFocus, isTrue);

      // Demoted to member: no invites, so no count around the button.
      await settleWith(tester, roster: [_member('u-me')]);
      expect(badge, findsNothing);
      expect(buttonFocus(), same(focus));
      expect(focus.hasPrimaryFocus, isTrue);

      // Promoted again: the count wraps the button once more.
      await settleWith(tester, roster: [owner]);
      expect(badge, findsOneWidget);
      expect(buttonFocus(), same(focus));
      expect(focus.hasPrimaryFocus, isTrue);
    });

    testWidgets('the badge is in the tertiary colours, not the error ones', (
      tester,
    ) async {
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);

      final scheme = Theme.of(tester.element(settings)).colorScheme;
      final drawn = tester.widget<Badge>(badge);
      expect(drawn.backgroundColor, scheme.tertiary);
      expect(drawn.textColor, scheme.onTertiary);
    });

    testWidgets('no badge when nothing awaits approval', (tester) async {
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: 0);
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);

      expect(invites.calls, hasLength(1));
      expect(badge, findsNothing);
      expectNamed(tester, _settingsCopy);
    });

    for (final role in [
      HouseholdRole.householdMember,
      HouseholdRole.householdGuest,
    ]) {
      testWidgets('a ${role.name} gets no badge, and no count is read', (
        tester,
      ) async {
        await tester.pumpWidget(withSettings());
        await settleWith(tester, roster: [_member('u-me', role: role)]);

        expect(settings, findsOneWidget);
        expect(badge, findsNothing);
        expectNamed(tester, _settingsCopy);
        expect(invites.calls, isEmpty);
      });
    }

    testWidgets('a composition without an invite client shows the button '
        'with no badge', (tester) async {
      await tester.pumpWidget(withSettings(withInvites: false));
      await settleWith(tester, roster: [owner]);

      expect(badge, findsNothing);
      expectNamed(tester, _settingsCopy);
    });

    testWidgets('a count that could not be read shows no badge', (
      tester,
    ) async {
      invites.onFetchHouseholdInvites = (_, _, _, _) async =>
          throw StateError('offline');
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);

      expect(invites.calls, hasLength(1));
      expect(badge, findsNothing);
      expectNamed(tester, _settingsCopy);
    });

    testWidgets('counts again on the way back from the settings screen', (
      tester,
    ) async {
      var awaiting = 2;
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: awaiting);
      await tester.pumpWidget(
        harness(
          invites: invites,
          // Pushes a real page, so leaving it uncovers this screen.
          onOpenSettings: (context, _) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('the settings')),
            ),
          ),
        ),
      );
      await settleWith(tester, roster: [owner]);
      expectNamed(tester, '$_settingsCopy, 2 awaiting approval');

      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('the settings'), findsOneWidget);
      expect(invites.calls, hasLength(1));

      // Both were approved there.
      awaiting = 0;
      Navigator.of(tester.element(find.text('the settings'))).pop();
      await tester.pumpAndSettle();

      expect(invites.calls, hasLength(2));
      expect(badge, findsNothing);
      expectNamed(tester, _settingsCopy);
    });

    testWidgets('a role that loses the invites loses the badge', (
      tester,
    ) async {
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);
      expect(badge, findsOneWidget);

      await settleWith(tester, roster: [_member('u-me')]);

      expect(settings, findsOneWidget);
      expect(badge, findsNothing);
      expectNamed(tester, _settingsCopy);
    });

    // Not `99+`, which the test font draws wider than the badge has room
    // for: its every glyph is a whole em wide.
    testWidgets('at normal text the badge is drawn at its own size, with one '
        'digit or two', (tester) async {
      for (final total in [2, 12]) {
        invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: total);
        await tester.pumpWidget(withSettings());
        await settleWith(tester, roster: [owner]);

        final drawn = tester.getRect(
          find.descendant(of: badge, matching: find.byType(Container)),
        );
        final laidOut = tester.getSize(
          find.descendant(of: badge, matching: find.byType(Container)),
        );
        expect(drawn.size, laidOut, reason: '$total: scaled down');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('past 99 the badge reads 99+, and the name says how many', (
      tester,
    ) async {
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: 1234, hasMore: true);
      await tester.pumpWidget(withSettings());
      await settleWith(tester, roster: [owner]);

      expect(
        find.descendant(of: badge, matching: find.text('99+')),
        findsOneWidget,
      );
      expectNamed(tester, '$_settingsCopy, 1234 awaiting approval');
    });

    // The button is the last in the app bar, at the window's edge, where a
    // badge that reached past the button's end would be cut off. A badge as
    // tall as large text makes it would cover the icon whole.
    // A long count is the widest badge, and a short one the tallest for its
    // width: scaled to the button's width, a long one is never tall.
    for (final (scale, total) in [
      (1.0, 2),
      (1.0, 1234),
      (2.0, 2),
      (2.0, 1234),
    ]) {
      testWidgets('at $scale text a badge of $total never widens the button, '
          'stays inside it and leaves the icon showing, at 320dp', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: total);

        await tester.pumpWidget(
          withSettings(textScaler: TextScaler.linear(scale)),
        );
        await settleWith(
          tester,
          household: _household(
            _id,
            name: 'The Sunday afternoon board game and biscuit society',
          ),
          roster: [owner],
        );

        expect(tester.takeException(), isNull);
        final button = tester.getRect(settings);
        expect(button.size, const Size.square(48));
        expect(button.right, lessThanOrEqualTo(320));
        final drawn = tester.getRect(
          find.descendant(of: badge, matching: find.byType(Container)),
        );
        expect(
          button.inflate(0.5).contains(drawn.topLeft) &&
              button.inflate(0.5).contains(drawn.bottomRight),
          isTrue,
          reason: 'the badge $drawn reaches outside the button $button',
        );
        final icon = tester.getRect(
          find.descendant(
            of: settings,
            matching: find.byIcon(Icons.settings_outlined),
          ),
        );
        expect(
          drawn.bottom,
          lessThanOrEqualTo(icon.top + icon.height * 2 / 3 + 0.5),
          reason: 'the badge $drawn covers the icon $icon',
        );
        expect(settings.hitTestable(), findsOneWidget);
      });
    }
  });

  group('held on its last drawing (#1272)', () {
    late HouseholdDepartures departures;

    final notFound = find.byKey(
      HouseholdDetailScreen.notFoundKey,
      skipOffstage: false,
    );

    setUp(() {
      departures = HouseholdDepartures();
      status.finished(HydrateOutcome.complete);
    });

    tearDown(() => departures.dispose());

    testWidgets('held while its household is held: the cache dropping it '
        'draws no not-found page', (tester) async {
      await tester.pumpWidget(harness(departures: departures));
      await settleWith(tester);

      departures.hold(_id);
      // The cache write that follows the server's yes: the person's own row
      // goes, and the membership gate hides the household.
      members.add(const []);
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.text('Sunday Crew'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(notFound, findsNothing);
    });

    testWidgets('without a hold, the cache dropping it draws the not-found '
        'page', (tester) async {
      await tester.pumpWidget(harness(departures: departures));
      await settleWith(tester);

      households.add(const []);
      await tester.pumpAndSettle();

      expect(notFound, findsOneWidget);
    });

    testWidgets('a hold on another household holds nothing', (tester) async {
      await tester.pumpWidget(harness(departures: departures));
      await settleWith(tester);

      departures.hold('h-2');
      households.add(const []);
      await tester.pumpAndSettle();

      expect(notFound, findsOneWidget);
    });

    testWidgets('let go without a departure, it draws what the cache holds '
        'now', (tester) async {
      await tester.pumpWidget(harness(departures: departures));
      await settleWith(tester);

      departures.hold(_id);
      households.add([_household(_id, name: 'Monday Crew')]);
      await tester.pumpAndSettle();
      expect(find.text('Sunday Crew'), findsOneWidget);
      expect(find.text('Monday Crew'), findsNothing);

      // As the settings screen does when it goes between the server's yes
      // and the cache write.
      departures.release(_id);
      await tester.pumpAndSettle();

      expect(find.text('Monday Crew'), findsOneWidget);
      expect(find.text('Sunday Crew'), findsNothing);

      // And it follows the cache from there on.
      households.add(const []);
      await tester.pumpAndSettle();
      expect(notFound, findsOneWidget);
    });

    testWidgets('let go while another screen is disposed, it draws the cache '
        'after that frame', (tester) async {
      // The settings screen lets go of its hold in its `dispose`, where no
      // widget may be marked for building.
      await tester.pumpWidget(
        harness(
          departures: departures,
          onOpenSettings: (context, id) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: _Probe(onDispose: () => departures.release(id)),
              ),
            ),
          ),
        ),
      );
      await settleWith(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();

      departures.hold(_id);
      households.add(const []);
      await tester.pumpAndSettle();
      expect(notFound, findsNothing);

      Navigator.of(tester.element(find.byType(_Probe))).pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(departures.isHeld(_id), isFalse);
      expect(notFound, findsOneWidget);
    });

    testWidgets('held under the id a reconcile moved it to (#306)', (
      tester,
    ) async {
      // Open under its local id when the server confirms it. The settings
      // screen is then opened with the server's id, and holds that one.
      String? reconciledTo;
      when(() => repository.reconciledHouseholdId(_id))
          .thenAnswer((_) => reconciledTo);
      final opened = <String>[];
      var backs = 0;
      await tester.pumpWidget(
        harness(
          pushed: true,
          departures: departures,
          onBack: (context) {
            backs++;
            Navigator.of(context).pop();
          },
          onOpenSettings: (_, id) => opened.add(id),
        ),
      );
      await settleWith(tester);
      reconciledTo = 'h-srv';
      members.add(const []);
      await tester.pump();
      households.add([_household('h-srv')]);
      await tester.pump();
      members.add([_member('u-me')]);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pump();
      expect(opened, ['h-srv']);

      departures.hold('h-srv');
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.text('Sunday Crew'), findsOneWidget);
      expect(notFound, findsNothing);

      departures.depart('h-srv');
      await tester.pumpAndSettle();

      expect(backs, 1);
      expect(find.byType(HouseholdDetailScreen), findsNothing);
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(departures.isHeld('h-srv'), isFalse);
      expect(departures.hasDeparted('h-srv'), isFalse);
    });
  });

  group('on a departure (#1272)', () {
    const settingsCopy = 'The settings';
    const formCopy = 'The form';
    late HouseholdDepartures departures;
    late int backs;

    final notFound = find.byKey(
      HouseholdDetailScreen.notFoundKey,
      skipOffstage: false,
    );

    setUp(() {
      departures = HouseholdDepartures();
      backs = 0;
      status.finished(HydrateOutcome.complete);
    });

    tearDown(() => departures.dispose());

    /// The screen over [_beneathCopy], with an `onBack` that pops, as the
    /// app's does, and a settings button that pushes a page over it.
    Widget pushedDetail() => harness(
      pushed: true,
      departures: departures,
      onBack: (context) {
        backs++;
        Navigator.of(context).pop();
      },
      onOpenSettings: (context, _) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text(settingsCopy)),
        ),
      ),
    );

    /// Opens the settings page over the screen, and a form over that, as the
    /// edit form is over the settings screen.
    Future<void> openSettingsAndForm(WidgetTester tester) async {
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text(settingsCopy))).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text(formCopy)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(formCopy), findsOneWidget);
    }

    void expectGone() {
      expect(find.text(formCopy, skipOffstage: false), findsNothing);
      expect(find.text(settingsCopy, skipOffstage: false), findsNothing);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.text(_beneathCopy), findsOneWidget);
    }

    testWidgets('on a departure, pops anything above it, then itself via '
        'onBack', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);
      await openSettingsAndForm(tester);

      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pumpAndSettle();

      expect(backs, 1);
      expectGone();
    });

    testWidgets('with nothing above it, pops itself alone', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pumpAndSettle();

      expect(backs, 1);
      expectGone();
    });

    testWidgets('a departure of another household does nothing', (
      tester,
    ) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);
      await openSettingsAndForm(tester);

      departures
        ..hold('h-2')
        ..depart('h-2');
      await tester.pumpAndSettle();

      expect(backs, 0);
      expect(find.text(formCopy), findsOneWidget);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );
      // Nor is the page held: it goes on drawing the cache.
      households.add([_household(_id, name: 'Monday Crew')]);
      await tester.pumpAndSettle();
      expect(find.text('Monday Crew', skipOffstage: false), findsOneWidget);
      // The other household's hold is not this screen's to let go.
      expect(departures.hasDeparted('h-2'), isTrue);
    });

    testWidgets('after a departure the hold is released', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // On its way out, and held until it has gone.
      expect(backs, 1);
      expect(find.byType(HouseholdDetailScreen), findsOneWidget);
      expect(departures.isHeld(_id), isTrue);
      expect(departures.hasDeparted(_id), isTrue);

      await tester.pumpAndSettle();

      expectGone();
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
    });

    testWidgets('a refresh that lands during the exit draws no not-found '
        'page', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      households.add(const []);

      // Frame by frame, to the end of the exit.
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFound, findsNothing, reason: 'frame $frame');
      }
      await tester.pumpAndSettle();

      expect(backs, 1);
      expectGone();
    });

    testWidgets('a departure with no hold before it freezes the page as it '
        'goes', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      departures.depart(_id);
      households.add(const []);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFound, findsNothing, reason: 'frame $frame');
      }
      await tester.pumpAndSettle();

      expect(backs, 1);
      expectGone();
      expect(departures.hasDeparted(_id), isFalse);
    });

    testWidgets('goes once, whatever the departures say next', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pump();
      // Another household's departure, while this screen is on its way out.
      departures
        ..hold('h-2')
        ..depart('h-2');
      await tester.pump(const Duration(milliseconds: 50));
      departures.release('h-2');
      await tester.pumpAndSettle();

      expect(backs, 1);
      expectGone();
    });

    testWidgets('an onBack that pops nothing is still called once, and the '
        'page stays held', (tester) async {
      await tester.pumpWidget(
        harness(departures: departures, onBack: (_) => backs++),
      );
      await settleWith(tester);

      departures
        ..hold(_id)
        ..depart(_id)
        ..hold('h-2')
        ..release('h-2');
      households.add(const []);
      await tester.pumpAndSettle();

      expect(backs, 1);
      expect(notFound, findsNothing);
      expect(find.text('Sunday Crew'), findsOneWidget);
      // Until the screen has gone.
      expect(departures.hasDeparted(_id), isTrue);
    });

    testWidgets('a departure that finds the screen already on its way out '
        'pops nothing, and is let go as the screen goes', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);

      // The late case: Back, then the departure.
      Navigator.of(tester.element(find.byType(HouseholdDetailScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pump();
      expect(departures.hasDeparted(_id), isTrue);
      await tester.pumpAndSettle();

      // The page beneath is still there: nothing was popped a second time.
      expect(backs, 0);
      expectGone();
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
    });

    testWidgets('with no way back, it lets go and draws the cache again', (
      tester,
    ) async {
      await tester.pumpWidget(harness(departures: departures));
      await settleWith(tester);

      departures.hold(_id);
      households.add(const []);
      await tester.pumpAndSettle();
      expect(notFound, findsNothing);

      departures.depart(_id);
      await tester.pumpAndSettle();

      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
      expect(notFound, findsOneWidget);
    });

    testWidgets('departures that outlive the screen hear nothing of its '
        'going', (tester) async {
      await tester.pumpWidget(pushedDetail());
      await settleWith(tester);
      Navigator.of(tester.element(find.byType(HouseholdDetailScreen))).pop();
      await tester.pumpAndSettle();
      expectGone();

      // The screen no longer listens.
      departures
        ..hold(_id)
        ..depart(_id);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(backs, 0);
      expect(find.text(_beneathCopy), findsOneWidget);
    });
  });

  group('focus after a departure (#743)', () {
    const settingsCopy = 'The settings';
    late HouseholdDepartures departures;
    late FocusNode heading;

    setUp(() {
      departures = HouseholdDepartures();
      heading = FocusNode(debugLabel: 'beneath heading', skipTraversal: true);
      status.finished(HydrateOutcome.complete);
    });

    tearDown(() {
      departures.dispose();
      heading.dispose();
    });

    /// The screen over a page that names its heading for a screen that
    /// leaves over it, as the household list and the invite inbox do. The
    /// page never had focus: the screen is the first route shown, as after
    /// a link straight to the household.
    Widget detailOverAHeading() => harness(
      pushed: true,
      departures: departures,
      onBack: (context) => Navigator.of(context).pop(),
      onOpenSettings: (context, _) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text(settingsCopy)),
        ),
      ),
      beneath: (_) => Scaffold(
        appBar: AppBar(
          title: BgeHeadingAnchor(node: heading, child: const Text('Beneath')),
        ),
        body: const Text(_beneathCopy),
      ),
    );

    void depart() => departures
      ..hold(_id)
      ..depart(_id);

    void expectGone() {
      expect(find.text(settingsCopy, skipOffstage: false), findsNothing);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.text(_beneathCopy), findsOneWidget);
    }

    testWidgets('asks the page beneath for its heading as it goes', (
      tester,
    ) async {
      await tester.pumpWidget(detailOverAHeading());
      await settleWith(tester);

      depart();
      await tester.pumpAndSettle();

      expectGone();
      expect(heading.hasPrimaryFocus, isTrue);
    });

    testWidgets('and with the settings page it closes on its way', (
      tester,
    ) async {
      await tester.pumpWidget(detailOverAHeading());
      await settleWith(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pumpAndSettle();
      expect(find.text(settingsCopy), findsOneWidget);

      depart();
      await tester.pumpAndSettle();

      expectGone();
      expect(heading.hasPrimaryFocus, isTrue);
    });

    testWidgets('Back asks for nothing', (tester) async {
      await tester.pumpWidget(detailOverAHeading());
      await settleWith(tester);

      Navigator.of(tester.element(find.byType(HouseholdDetailScreen))).pop();
      await tester.pumpAndSettle();

      expectGone();
      expect(heading.hasFocus, isFalse);
    });

    testWidgets('nor does a departure that finds the screen already on its '
        'way out by Back', (tester) async {
      await tester.pumpWidget(detailOverAHeading());
      await settleWith(tester);

      Navigator.of(tester.element(find.byType(HouseholdDetailScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      depart();
      await tester.pumpAndSettle();

      expectGone();
      expect(heading.hasFocus, isFalse);
    });
  });

  group('under the settings screen (#1272)', () {
    late HouseholdDepartures departures;
    late _MockMemberRemote remote;
    late int backs;
    late int settingsBacks;

    final zed = _member(
      'u-2',
      role: HouseholdRole.householdOwner,
      displayName: 'Zed',
    );
    final leave = find.byKey(HouseholdSettingsScreen.leaveKey);
    final notFoundCopy = find.text(_notFoundCopy, skipOffstage: false);

    setUp(() {
      departures = HouseholdDepartures();
      remote = _MockMemberRemote();
      backs = 0;
      settingsBacks = 0;
      status.finished(HydrateOutcome.complete);
      when(() => remote.leave(any())).thenAnswer((_) async => _member('u-me'));
    });

    tearDown(() => departures.dispose());

    /// The screen over [_beneathCopy], whose settings button pushes the real
    /// settings screen over it, on the same repository and departures.
    Widget detailUnderSettings() => harness(
      pushed: true,
      departures: departures,
      onBack: (context) {
        backs++;
        Navigator.of(context).pop();
      },
      onOpenSettings: (context, householdId) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => HouseholdSettingsScreen(
            householdId: householdId,
            repository: repository,
            session: FakeSessionLease(),
            hydration: status.watch(),
            onBack: (context) {
              settingsBacks++;
              Navigator.of(context).pop();
            },
            departures: departures,
            members: remote,
            onMembershipChanged: () async {},
          ),
        ),
      ),
    );

    /// Opens the settings screen and confirms its Leave, up to the request.
    /// [land] lands the household on both screens: the streams replay
    /// nothing to the settings screen's own read.
    Future<void> confirmLeave(
      WidgetTester tester, {
      required void Function() land,
    }) async {
      land();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdDetailScreen.settingsKey));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      land();
      await tester.pumpAndSettle();
      await tester.ensureVisible(leave);
      await tester.pumpAndSettle();
      await tester.tap(leave);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(HouseholdSettingsScreen.leaveConfirmKey));
    }

    testWidgets('a leave there takes both screens away, and neither draws '
        'the not-found page', (tester) async {
      // The hardest cache to hold against: its write takes the household
      // out of both reads at once, each read is delivered as it is taken
      // out, and the write itself takes a while to end. The settings
      // screen's hold still lands first.
      final syncHouseholds = StreamController<List<Household>>.broadcast(
        sync: true,
      );
      final syncMembers = StreamController<List<HouseholdMember>>.broadcast(
        sync: true,
      );
      addTearDown(syncHouseholds.close);
      addTearDown(syncMembers.close);
      when(repository.watchHouseholds).thenAnswer((_) => syncHouseholds.stream);
      when(
        () => repository.watchMembers(any()),
      ).thenAnswer((_) => syncMembers.stream);
      final write = Completer<void>();
      bool? heldAtWrite;
      when(() => repository.removeCachedMember(any(), any())).thenAnswer((_) {
        heldAtWrite = departures.isHeld(_id);
        syncMembers.add([zed]);
        syncHouseholds.add(const []);
        return write.future;
      });
      await tester.pumpWidget(detailUnderSettings());

      await confirmLeave(
        tester,
        land: () {
          syncHouseholds.add([_household(_id)]);
          syncMembers.add([_member('u-me'), zed]);
        },
      );
      // Frame by frame while the cache has dropped the household and both
      // screens are still up: held, under the settings screen.
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFoundCopy, findsNothing, reason: 'held, frame $frame');
      }
      // This test's own premise, not a rule: the write found the household
      // not yet held. The hold was on its way from the settings screen's
      // listener, and landed before either screen's read did.
      expect(heldAtWrite, isFalse);
      expect(departures.isHeld(_id), isTrue);
      expect(departures.hasDeparted(_id), isFalse);
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsOneWidget,
      );

      // Then to the end of both exits.
      write.complete();
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(notFoundCopy, findsNothing, reason: 'going, frame $frame');
      }
      await tester.pumpAndSettle();

      expect(
        find.byType(HouseholdSettingsScreen, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byType(HouseholdDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.text(_beneathCopy), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('You left Sunday Crew.'),
        ),
        findsOneWidget,
      );
      // This screen took both away; the settings screen went nowhere itself.
      expect(backs, 1);
      expect(settingsBacks, 0);
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
    });

    testWidgets('Back there between the yes and the cache write: the page '
        'draws the cache again', (tester) async {
      final write = Completer<void>();
      when(
        () => repository.removeCachedMember(any(), any()),
      ).thenAnswer((_) => write.future);
      await tester.pumpWidget(detailUnderSettings());

      await confirmLeave(
        tester,
        land: () {
          households.add([_household(_id)]);
          members.add([_member('u-me'), zed]);
        },
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(departures.isHeld(_id), isTrue);

      // A rename lands while the household is held, which the page beneath
      // does not draw.
      final page = find.byType(HouseholdDetailScreen, skipOffstage: false);
      Finder onPage(String name) => find.descendant(
        of: page,
        matching: find.text(name, skipOffstage: false),
      );
      households.add([_household(_id, name: 'Monday Crew')]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(onPage('Sunday Crew'), findsOneWidget);
      expect(onPage('Monday Crew'), findsNothing);

      Navigator.of(tester.element(leave)).pop();
      await tester.pumpAndSettle();

      // The settings screen let go as it went, with no departure, so the
      // page stays, and draws the household as it is now.
      expect(tester.takeException(), isNull);
      expect(
        find.byType(HouseholdSettingsScreen, skipOffstage: false),
        findsNothing,
      );
      expect(departures.isHeld(_id), isFalse);
      expect(backs, 0);
      expect(onPage('Monday Crew'), findsOneWidget);
      expect(onPage('Sunday Crew'), findsNothing);

      // The late answer departs nothing.
      write.complete();
      await tester.pumpAndSettle();
      expect(departures.hasDeparted(_id), isFalse);
      expect(backs, 0);
      expect(page, findsOneWidget);
    });
  });

  group('accessibility audit', () {
    late _MockMemberRemote remote;
    late FakeHouseholdInviteRemote invites;
    late FakeGamePoolRepository gamePool;

    setUpAll(() {
      registerFallbackValue(_member('u-fallback'));
      registerFallbackValue(<HouseholdMember>[]);
      registerFallbackValue(HouseholdRole.householdMember);
    });

    setUp(() {
      remote = _MockMemberRemote();
      gamePool = FakeGamePoolRepository()
        ..store(_id, [
          GamePoolGame(
            gameId: 'g1',
            title: 'Azul',
            owners: [gamePoolOwner('sam', 'Tabletop', name: 'Sam')],
          ),
        ]);
      // Two invites await approval, which an owner's settings button says.
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
      when(() => repository.cacheMember(any())).thenAnswer((_) async {});
      when(() => repository.updateCachedMembers(any()))
          .thenAnswer((_) async {});
      when(() => repository.removeCachedMember(any(), any()))
          .thenAnswer((_) async {});
    });

    /// The screen as the shell composes it, with every entry and row it can
    /// offer passed, so the viewer's role alone decides which show. The
    /// events section is a stand-in: the household package can't build the
    /// real one. [started] and [finished] move the hydrate as it is built,
    /// which `auditScreen` does once per cell. [offline] holds the connection
    /// down through a notifier of the cell's own, which goes with it, as the
    /// cell's departures do.
    Widget Function(ThemeData) screen({
      bool started = false,
      HydrateOutcome? finished,
      Future<void> Function()? onRetry,
      bool offline = false,
    }) => (theme) {
      if (started) status.started();
      if (finished != null) status.finished(finished);
      final notifier = offline ? ValueNotifier(true) : null;
      if (notifier != null) addTearDown(notifier.dispose);
      final departures = HouseholdDepartures();
      addTearDown(departures.dispose);
      return harness(
        theme: theme,
        onBack: (_) {},
        onRetry: onRetry,
        departures: departures,
        invites: invites,
        onOpenSettings: (_, _) {},
        onNewEvent: (_, _) {},
        eventsSection: (_, _) =>
            const Text('No upcoming events with a confirmed date.'),
        gamesEntry: (_, id) => HouseholdGamesEntry(
          householdId: id,
          repository: gamePool,
          onOpen: () {},
        ),
        members: remote,
        onMembershipChanged: () async {},
        offline: notifier,
      );
    };

    final owner = _member('u-me', role: HouseholdRole.householdOwner);
    // A co-owner. An owner may only remove another owner, so her menu holds
    // Remove alone.
    final amy = _member(
      'u-3',
      role: HouseholdRole.householdOwner,
      displayName: 'Amy',
    );
    // A member, so the owner's menu on him holds every action.
    final zed = _member('u-2', displayName: 'Zed');

    Finder menuOf(String userId) =>
        find.byKey(HouseholdDetailScreen.memberActionsKey(userId));

    /// The owner's page: the role with the most controls.
    Future<void> settleAsOwner(WidgetTester tester) => settleWith(
      tester,
      household: _household(
        _id,
        description: 'Board games, every Sunday.',
        reach: Reach.friends,
        language: const LanguageTagRef(
          id: 'l-pt',
          tag: 'pt-BR',
          name: 'Portuguese (Brazil)',
        ),
      ),
      roster: [owner, amy, zed],
    );

    void expectOwnersControls(WidgetTester tester) {
      for (final key in [
        HouseholdDetailScreen.settingsKey,
        HouseholdDetailScreen.eventsHeadingKey,
        HouseholdGamesEntry.entryKey,
        HouseholdDetailScreen.newEventKey,
      ]) {
        expect(find.byKey(key), findsOneWidget, reason: '$key');
      }
      expect(menuOf('u-2'), findsOneWidget);
      expect(menuOf('u-3'), findsOneWidget);
      // The settings button's badge, and its name.
      expect(
        find.descendant(of: find.byType(Badge), matching: find.text('2')),
        findsOneWidget,
      );
      expect(
        find.byTooltip('$_settingsCopy, 2 awaiting approval'),
        findsOneWidget,
      );
    }

    /// From the owner's page, opens Zed's menu, where the owner's every
    /// member action is.
    Future<void> openZedsMenu(WidgetTester tester) async {
      // The reach and language lines push the roster down at 2.0, as the
      // description does.
      await tester.ensureVisible(menuOf('u-2'));
      await tester.pumpAndSettle();
      await tester.tap(menuOf('u-2'));
      await tester.pumpAndSettle();
      expect(find.byKey(HouseholdDetailScreen.changeRoleKey), findsOneWidget);
      expect(find.byKey(HouseholdDetailScreen.removeKey), findsOneWidget);
      // The last item is on screen, not merely built in a panel that scrolls.
      expect(
        find.byKey(HouseholdDetailScreen.makeOwnerKey).hitTestable(),
        findsOneWidget,
      );
    }

    /// Chooses [item] from Zed's menu. A menu item's onPressed runs after
    /// the frame, which the settle covers.
    Future<void> chooseOnZed(WidgetTester tester, Key item) async {
      await openZedsMenu(tester);
      await tester.tap(find.byKey(item));
      await tester.pumpAndSettle();
    }

    final guestOption = find.byKey(
      HouseholdDetailScreen.roleOptionKey(HouseholdRole.householdGuest),
    );

    Future<void> openRoleDialog(WidgetTester tester) async {
      await chooseOnZed(tester, HouseholdDetailScreen.changeRoleKey);
      expect(guestOption, findsOneWidget);
    }

    Future<void> openRemoveConfirm(WidgetTester tester) async {
      await chooseOnZed(tester, HouseholdDetailScreen.removeKey);
      expect(find.text('Remove Zed?'), findsOneWidget);
    }

    Future<void> confirmRemove(WidgetTester tester) async {
      await openRemoveConfirm(tester);
      await tester.tap(find.byKey(HouseholdDetailScreen.removeConfirmKey));
    }

    auditScreen(
      'loading',
      build: screen(started: true),
      settle: false,
      arrange: (tester) async {
        households.add(const []);
        await tester.pump();
        expect(find.byKey(HouseholdDetailScreen.loadingKey), findsOneWidget);
      },
    );

    auditScreen(
      'error',
      build: screen(),
      arrange: (tester) async {
        households.addError(StateError('unauthenticated'));
        await tester.pumpAndSettle();
        expect(find.byKey(HouseholdDetailScreen.errorKey), findsOneWidget);
      },
    );

    auditScreen(
      'not found, with its banner',
      build: screen(finished: HydrateOutcome.failed, onRetry: () async {}),
      arrange: (tester) async {
        households.add(const []);
        await tester.pumpAndSettle();
        expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
        expect(find.text(_refreshFailedCopy), findsOneWidget);
        expect(
          find.byKey(HouseholdDetailScreen.refreshRetryKey),
          findsOneWidget,
        );
        expect(
          find.byKey(HouseholdDetailScreen.notFoundBackKey),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'ready as owner',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        expectOwnersControls(tester);
      },
    );

    auditScreen(
      'ready as owner, scrolled to the end',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await scrollPageToEnd(tester);
        expectOwnersControls(tester);
      },
    );

    // At 320dp × 2.0 the page is over two views long. The invites entry
    // starts below the fold, and the end leaves it half under the top edge,
    // where Flutter's tap-target check skips it. This audits the page in a
    // view tall enough to hold it whole (#50).
    auditScreen(
      'ready as owner, whole page',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await useWholePage(tester);
        expectOwnersControls(tester);
        expectWholePage(tester);
      },
    );

    auditScreen(
      'ready as guest',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleWith(
          tester,
          roster: [
            _member('u-me', role: HouseholdRole.householdGuest),
            _member(
              'u-2',
              role: HouseholdRole.householdOwner,
              displayName: 'Zed',
            ),
          ],
        );
        // The fewest controls: the settings button with no badge, and the
        // events.
        expect(find.byKey(HouseholdDetailScreen.newEventKey), findsNothing);
        expect(menuOf('u-2'), findsNothing);
        expect(find.byTooltip(_settingsCopy), findsOneWidget);
        expect(find.byType(Badge), findsNothing);
        expect(
          find.byKey(HouseholdDetailScreen.eventsHeadingKey),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'refresh failed, with retry',
      build: screen(finished: HydrateOutcome.failed, onRetry: () async {}),
      arrange: (tester) async {
        await settleAsOwner(tester);
        expect(find.text(_refreshFailedCopy), findsOneWidget);
        expect(
          find.byKey(HouseholdDetailScreen.refreshRetryKey),
          findsOneWidget,
        );
      },
    );

    // The pass never ends, so the retry keeps spinning.
    auditScreen(
      'refreshing',
      build: screen(
        finished: HydrateOutcome.failed,
        onRetry: () => Completer<void>().future,
      ),
      settle: false,
      arrange: (tester) async {
        await settleAsOwner(tester);
        await tester.tap(find.byKey(HouseholdDetailScreen.refreshRetryKey));
        await tester.pump();
        status.started();
        await tester.pump();
        // The banner's message and the busy button's own label.
        expect(find.text(_refreshingCopy), findsNWidgets(2));
      },
    );

    auditScreen(
      'member menu open',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openZedsMenu(tester);
      },
    );

    auditScreen(
      'member menu open, offline',
      build: screen(finished: HydrateOutcome.complete, offline: true),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openZedsMenu(tester);
        expect(
          tester
              .widget<MenuItemButton>(
                find.byKey(HouseholdDetailScreen.removeKey),
              )
              .onPressed,
          isNull,
        );
      },
    );

    auditScreen(
      'role dialog',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openRoleDialog(tester);
      },
    );

    // At 320dp × 2.0 the dialog's options run some 1700dp past its fold,
    // and the middle one alone is taller than the dialog, so no scroll
    // shows it whole. This audits them all in a view tall enough to hold
    // the dialog whole (#50).
    auditScreen(
      'role dialog, whole page',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await useWholePage(tester);
        await openRoleDialog(tester);
        // Its title and options scroll, and its buttons stay put under them.
        expectWholePage(tester, within: find.byType(AlertDialog));
        expect(guestOption.hitTestable(), findsOneWidget);
      },
    );

    auditScreen(
      'role dialog, another role chosen',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openRoleDialog(tester);
        // Scrolls the dialog to it at 320dp × 2.0.
        await tester.ensureVisible(guestOption);
        await tester.pumpAndSettle();
        await tester.tap(guestOption);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(find.byKey(HouseholdDetailScreen.roleSaveKey))
              .onPressed,
          isNotNull,
        );
      },
    );

    auditScreen(
      'remove confirm',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openRemoveConfirm(tester);
      },
    );

    auditScreen(
      'make owner confirm',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await chooseOnZed(tester, HouseholdDetailScreen.makeOwnerKey);
        expect(find.text('Make Zed the owner?'), findsOneWidget);
        expect(
          find.byKey(HouseholdDetailScreen.makeOwnerConfirmKey).hitTestable(),
          findsOneWidget,
        );
      },
    );

    // The removal never answers, so Zed's menu keeps spinning.
    auditScreen(
      'remove in flight',
      build: screen(finished: HydrateOutcome.complete),
      settle: false,
      arrange: (tester) async {
        when(() => remote.remove(any(), any()))
            .thenAnswer((_) => Completer<HouseholdMember>().future);
        await settleAsOwner(tester);
        await confirmRemove(tester);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.descendant(
            of: menuOf('u-2'),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'member outcome, removed',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        when(() => remote.remove(any(), any())).thenAnswer((_) async => zed);
        await settleAsOwner(tester);
        await confirmRemove(tester);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.memberOutcomeKey),
            matching: find.text('Removed from the household.'),
          ),
          findsOneWidget,
        );
        expect(
          find
              .byKey(HouseholdDetailScreen.memberOutcomeDismissKey)
              .hitTestable(),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'member outcome, failed',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        when(() => remote.remove(any(), any()))
            .thenThrow(const HouseholdMemberTransientException('down'));
        await settleAsOwner(tester);
        await confirmRemove(tester);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(HouseholdDetailScreen.memberOutcomeKey),
            matching: find.text("Couldn't reach the server. Try again."),
          ),
          findsOneWidget,
        );
        expect(
          find
              .byKey(HouseholdDetailScreen.memberOutcomeDismissKey)
              .hitTestable(),
          findsOneWidget,
        );
      },
    );
  });
}

class _Probe extends StatefulWidget {
  const _Probe({required this.onDispose, super.key});

  final VoidCallback onDispose;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 40);
}
