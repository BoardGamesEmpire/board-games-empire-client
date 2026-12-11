import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_collection_sharing.dart';
import '../support/fake_household_invite_remote.dart';

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

class _MockMemberRemote extends Mock
    implements HouseholdMemberRemoteDataSource {}

const _id = 'h-1';

Household _household(String id, {String name = 'Sunday Crew'}) => Household(
  id: id,
  name: name,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

HouseholdMember _member(
  String userId, {
  HouseholdRole? role = HouseholdRole.householdMember,
  String? displayName,
}) => HouseholdMember(
  id: 'm-$userId',
  userId: userId,
  householdId: _id,
  role: role,
  displayName: displayName,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const _notFoundCopy = "We couldn't find this household";
const _errorCopy = "We couldn't open this household.";
const _refreshFailedCopy = "This may be out of date — we couldn't refresh it.";
const _onlineOnlyCopy = "Available when you're online";

/// A co-owner, so an owner's Leave is offered enabled.
final HouseholdMember _coOwner = _member(
  'u-2',
  role: HouseholdRole.householdOwner,
  displayName: 'Zed',
);

/// Pins the household settings screen (#1272): what it holds for each role,
/// in what order, and its own not-found, loading and error surfaces. Leave,
/// in its Danger zone, is pinned in `household_settings_leave_test.dart`.
void main() {
  late _MockHouseholdRepository repository;
  late StreamController<List<Household>> households;
  late StreamController<List<HouseholdMember>> members;
  late HouseholdHydrationStatus status;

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

  Widget harness({
    String householdId = _id,
    ThemeData? theme,
    void Function(BuildContext context)? onBack,
    void Function(BuildContext context)? onBackToHouseholds,
    Future<void> Function()? onRetry,
    HouseholdDepartures? departures,
    HouseholdInviteRemoteDataSource? invites,
    void Function(BuildContext context, String householdId)? onOpenInvites,
    void Function(BuildContext context, String householdId)? onEdit,
    void Function(BuildContext context, String householdId)? onInvite,
    HouseholdBlockBuilder? sharingSection,
    HouseholdMemberRemoteDataSource? members,
    Future<void> Function()? onMembershipChanged,
    ValueListenable<bool>? offline,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
    supportedLocales: HouseholdLocalizations.supportedLocales,
    // As the shell hosts it, above the navigator, so menus and pop-ups read
    // it too.
    builder: offline == null
        ? null
        : (context, child) => ValueListenableBuilder<bool>(
            valueListenable: offline,
            child: child,
            builder: (context, isOffline, child) => BgeConnectivityScope(
              offline: isOffline,
              noticeShowing: isOffline,
              onlineOnlyReason: _onlineOnlyCopy,
              child: child!,
            ),
          ),
    home: HouseholdSettingsScreen(
      householdId: householdId,
      repository: repository,
      session: FakeSessionLease(),
      hydration: status.watch(),
      onBack: onBack,
      onBackToHouseholds: onBackToHouseholds,
      onRetry: onRetry,
      departures: departures,
      invites: invites,
      onOpenInvites: onOpenInvites,
      onEdit: onEdit,
      onInvite: onInvite,
      sharingSection: sharingSection,
      members: members,
      onMembershipChanged: onMembershipChanged,
    ),
  );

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

  final edit = find.byKey(HouseholdSettingsScreen.editKey);
  final invitesEntry = find.byKey(HouseholdSettingsScreen.invitesKey);
  final inviteRow = find.byKey(HouseholdSettingsScreen.inviteKey);
  final sharingHeading = find.byKey(HouseholdSettingsScreen.sharingHeadingKey);
  final dangerZone = find.byKey(HouseholdSettingsScreen.dangerZoneKey);
  final leave = find.byKey(HouseholdSettingsScreen.leaveKey);

  group('what it holds, by role (#1272)', () {
    const sectionKey = Key('sharing');
    late FakeHouseholdInviteRemote invites;

    setUp(() {
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
    });

    /// Everything the composition can pass, so the viewer's role alone
    /// decides what shows.
    Widget everything() => harness(
      onBack: (_) {},
      invites: invites,
      onOpenInvites: (_, _) {},
      onEdit: (_, _) {},
      onInvite: (_, _) {},
      sharingSection: (_, _) =>
          const Placeholder(key: sectionKey, fallbackHeight: 40),
      members: _MockMemberRemote(),
      onMembershipChanged: () async {},
    );

    Household underDirect() => _household(_id).copyWith(
      settings: const HouseholdSettings(
        memberInvitePolicy: MemberInvitePolicy.direct,
      ),
    );

    testWidgets('an owner sees Edit, Invites, Your sharing and a Danger zone '
        'with Leave, in that order', (tester) async {
      await tester.pumpWidget(everything());
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          _coOwner,
        ],
      );

      expect(find.text('Household settings'), findsOneWidget);
      double top(Finder finder) => tester.getTopLeft(finder).dy;
      double bottom(Finder finder) => tester.getBottomLeft(finder).dy;
      expect(top(invitesEntry), greaterThan(bottom(edit)));
      expect(top(sharingHeading), greaterThan(bottom(invitesEntry)));
      expect(top(find.byKey(sectionKey)), greaterThan(bottom(sharingHeading)));
      expect(top(dangerZone), greaterThan(bottom(find.byKey(sectionKey))));
      expect(
        find.descendant(of: dangerZone, matching: find.text('Danger zone')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dangerZone, matching: leave),
        findsOneWidget,
      );
      // The Danger zone ends the page: it is the last of the page's blocks.
      final blocks = tester.widget<Column>(
        find.ancestor(of: dangerZone, matching: find.byType(Column)).first,
      );
      expect(blocks.children.last.key, HouseholdSettingsScreen.dangerZoneKey);
      // An owner has the invites entry, so no member's Invite row.
      expect(inviteRow, findsNothing);
    });

    for (final (role, household, shown) in [
      (
        HouseholdRole.householdAdmin,
        _household(_id),
        {edit, invitesEntry, sharingHeading, dangerZone, leave},
      ),
      (
        HouseholdRole.householdMember,
        underDirect(),
        {inviteRow, sharingHeading, dangerZone, leave},
      ),
      (
        HouseholdRole.householdGuest,
        underDirect(),
        {sharingHeading, dangerZone, leave},
      ),
    ]) {
      testWidgets('${role.name} sees what the role table gives it', (
        tester,
      ) async {
        await tester.pumpWidget(everything());
        await settleWith(
          tester,
          household: household,
          roster: [
            _member('u-me', role: role),
            _coOwner,
          ],
        );

        final actions = householdActionsFor(household, role);
        expect(
          edit,
          actions.contains(HouseholdAction.edit) ? findsOne : findsNothing,
        );
        expect(
          invitesEntry,
          actions.contains(HouseholdAction.manageInvites)
              ? findsOne
              : findsNothing,
        );
        expect(
          inviteRow,
          actions.contains(HouseholdAction.sendInvite) &&
                  !actions.contains(HouseholdAction.manageInvites)
              ? findsOne
              : findsNothing,
        );
        expect(
          leave,
          actions.contains(HouseholdAction.leave) ? findsOne : findsNothing,
        );
        for (final finder in [
          edit,
          invitesEntry,
          inviteRow,
          sharingHeading,
          dangerZone,
          leave,
        ]) {
          expect(
            finder,
            shown.contains(finder) ? findsOneWidget : findsNothing,
            reason: '${role.name}: $finder',
          );
        }
      });
    }

    testWidgets('a household the server does not know yet shows none of '
        'them', (tester) async {
      await tester.pumpWidget(everything());
      await settleWith(
        tester,
        household: underDirect().copyWith(isLocalOnly: true),
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(find.text('Household settings'), findsOneWidget);
      for (final finder in [
        edit,
        invitesEntry,
        inviteRow,
        sharingHeading,
        find.byKey(sectionKey),
        dangerZone,
        leave,
      ]) {
        expect(finder, findsNothing, reason: '$finder');
      }
      expect(invites.calls, isEmpty);
    });

    testWidgets('without Leave or Delete, there is no Danger zone', (
      tester,
    ) async {
      // No member client and no household client, so neither Leave nor
      // Delete, and nothing else is destructive.
      await tester.pumpWidget(
        harness(onEdit: (_, _) {}, sharingSection: (_, _) => const Text('x')),
      );
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(edit, findsOneWidget);
      expect(dangerZone, findsNothing);
      expect(find.text('Danger zone'), findsNothing);
    });
  });

  group('the Edit row (#476)', () {
    late List<String> edited;

    setUp(() => edited = []);

    Widget withEdit() =>
        harness(onEdit: (_, householdId) => edited.add(householdId));

    testWidgets('an owner sees Edit household, with a way on', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(
        find.descendant(of: edit, matching: find.text('Edit household')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: edit, matching: find.byIcon(Icons.edit_outlined)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: edit, matching: find.byIcon(Icons.chevron_right)),
        findsOneWidget,
      );
    });

    testWidgets('a focused Edit row is ringed (#758)', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(
        await keyboardFocusShowsRing(tester, find.text('Edit household')),
        isTrue,
      );
    });

    testWidgets('an admin sees Edit', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdAdmin)],
      );

      expect(edit, findsOneWidget);
    });

    testWidgets('a member does not see Edit', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(tester);

      expect(edit, findsNothing);
    });

    testWidgets('a household not yet synced has no Edit', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(edit, findsNothing);
    });

    testWidgets('no onEdit, no Edit', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(edit, findsNothing);
    });

    testWidgets('Edit opens onEdit with the household id', (tester) async {
      await tester.pumpWidget(withEdit());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      await tester.tap(edit);
      await tester.pump();

      expect(edited, [_id]);
    });
  });

  group('the invites entry (#455, #489)', () {
    late FakeHouseholdInviteRemote invites;
    late List<String> opened;

    setUp(() {
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
      opened = [];
    });

    Widget withInvites() => harness(
      invites: invites,
      // Pushes a real page, so leaving it uncovers this screen.
      onOpenInvites: (context, householdId) {
        opened.add(householdId);
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('the invites')),
          ),
        );
      },
    );

    testWidgets('an owner sees it, with what awaits approval', (tester) async {
      await tester.pumpWidget(withInvites());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(invitesEntry, findsOneWidget);
      expect(find.text('2 awaiting approval'), findsOneWidget);
    });

    testWidgets('a focused invites entry is ringed (#758)', (tester) async {
      await tester.pumpWidget(withInvites());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(
        await keyboardFocusShowsRing(
          tester,
          find.descendant(of: invitesEntry, matching: find.byType(Text)).first,
        ),
        isTrue,
      );
    });

    testWidgets('the count is read again when a member leaves the roster, as '
        'a removal sent from the household screen beneath does', (
      tester,
    ) async {
      // The removed guest's invite was the one awaiting approval: the server
      // revoked it with the removal.
      var awaiting = 1;
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: awaiting);
      final guest = _member('u-guest', role: HouseholdRole.householdGuest);
      final owner = _member('u-me', role: HouseholdRole.householdOwner);
      await tester.pumpWidget(withInvites());
      await settleWith(tester, roster: [owner, guest]);
      expect(find.text('1 awaiting approval'), findsOneWidget);
      final reads = invites.calls.length;

      // A roster that only changes reads nothing more.
      members.add([owner, guest]);
      await tester.pumpAndSettle();
      expect(invites.calls.length, reads);

      awaiting = 0;
      members.add([owner]);
      await tester.pumpAndSettle();

      expect(invites.calls.length, reads + 1);
      expect(invitesEntry, findsOneWidget);
      expect(find.textContaining('awaiting approval'), findsNothing);
    });

    testWidgets('no count is shown when nothing awaits approval', (
      tester,
    ) async {
      invites.onFetchHouseholdInvites = (_, _, _, limit) async =>
          pageOf(const [], limit: limit, total: 0);
      await tester.pumpWidget(withInvites());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdAdmin)],
      );

      expect(invitesEntry, findsOneWidget);
      expect(find.textContaining('awaiting approval'), findsNothing);
    });

    testWidgets('a member does not see it', (tester) async {
      await tester.pumpWidget(withInvites());
      await settleWith(tester);

      expect(invitesEntry, findsNothing);
      expect(invites.calls, isEmpty);
    });

    testWidgets('a household the server does not know yet has none, and '
        'nothing is asked', (tester) async {
      await tester.pumpWidget(withInvites());
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(invitesEntry, findsNothing);
      expect(invites.calls, isEmpty);
    });

    testWidgets('a composition without invites has none', (tester) async {
      await tester.pumpWidget(harness());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(invitesEntry, findsNothing);
    });

    testWidgets("opens the household's invites, and counts again on the "
        'way back', (tester) async {
      await tester.pumpWidget(withInvites());
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      await tester.tap(invitesEntry);
      await tester.pumpAndSettle();
      expect(opened, [_id]);
      expect(find.text('the invites'), findsOneWidget);
      expect(invites.calls, hasLength(1));

      Navigator.of(tester.element(find.text('the invites'))).pop();
      await tester.pumpAndSettle();

      expect(invites.calls, hasLength(2));
    });
  });

  group('the Invite row (#569)', () {
    late FakeHouseholdInviteRemote invites;
    late List<String> invited;

    setUp(() {
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 0);
      invited = [];
    });

    Widget withInvite() => harness(
      invites: invites,
      onOpenInvites: (_, _) {},
      onInvite: (_, householdId) => invited.add(householdId),
    );

    Household under(MemberInvitePolicy? policy) => _household(_id).copyWith(
      settings: policy == null
          ? null
          : HouseholdSettings(memberInvitePolicy: policy),
    );

    testWidgets('a member under Direct gets the Invite row, not the invites '
        'entry', (tester) async {
      await tester.pumpWidget(withInvite());
      await settleWith(tester, household: under(MemberInvitePolicy.direct));

      expect(
        find.descendant(of: inviteRow, matching: find.text('Invite someone')),
        findsOneWidget,
      );
      expect(invitesEntry, findsNothing);
      expect(invites.calls, isEmpty);
    });

    testWidgets('a focused Invite row is ringed (#758)', (tester) async {
      await tester.pumpWidget(withInvite());
      await settleWith(tester, household: under(MemberInvitePolicy.direct));

      expect(
        await keyboardFocusShowsRing(tester, find.text('Invite someone')),
        isTrue,
      );
    });

    testWidgets('a member under NeedsApproval gets the Invite row', (
      tester,
    ) async {
      await tester.pumpWidget(withInvite());
      await settleWith(
        tester,
        household: under(MemberInvitePolicy.needsApproval),
      );

      expect(inviteRow, findsOneWidget);
    });

    testWidgets('a member under Off gets no Invite row', (tester) async {
      await tester.pumpWidget(withInvite());
      await settleWith(tester, household: under(MemberInvitePolicy.off));

      expect(inviteRow, findsNothing);
      expect(invitesEntry, findsNothing);
    });

    testWidgets('a member gets no Invite row while the policy is unknown', (
      tester,
    ) async {
      for (final policy in [null, MemberInvitePolicy.unknown]) {
        await tester.pumpWidget(withInvite());
        await settleWith(tester, household: under(policy));

        expect(inviteRow, findsNothing, reason: '$policy');
      }
    });

    testWidgets('an owner gets the invites entry, not the Invite row', (
      tester,
    ) async {
      await tester.pumpWidget(withInvite());
      await settleWith(
        tester,
        household: under(MemberInvitePolicy.direct),
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );

      expect(invitesEntry, findsOneWidget);
      expect(inviteRow, findsNothing);
    });

    testWidgets('a local-only household offers no Invite row', (tester) async {
      await tester.pumpWidget(withInvite());
      await settleWith(
        tester,
        household: under(MemberInvitePolicy.direct).copyWith(isLocalOnly: true),
      );

      expect(inviteRow, findsNothing);
    });

    testWidgets('no onInvite, no Invite row', (tester) async {
      await tester.pumpWidget(harness(invites: invites));
      await settleWith(tester, household: under(MemberInvitePolicy.direct));

      expect(inviteRow, findsNothing);
    });

    testWidgets("tapping Invite calls onInvite with the household's id", (
      tester,
    ) async {
      await tester.pumpWidget(withInvite());
      await settleWith(tester, household: under(MemberInvitePolicy.direct));

      await tester.tap(inviteRow);
      await tester.pump();

      expect(invited, [_id]);
    });
  });

  group('the "Your sharing" section (#493)', () {
    const sectionKey = Key('sharing');
    late List<String> built;

    setUp(() => built = []);

    Widget section(BuildContext context, String householdId) {
      built.add(householdId);
      return const Placeholder(key: sectionKey, fallbackHeight: 40);
    }

    testWidgets('sits under its heading, before the Danger zone, and passes '
        'the household id', (tester) async {
      await tester.pumpWidget(
        harness(
          onBack: (_) {},
          sharingSection: section,
          members: _MockMemberRemote(),
          onMembershipChanged: () async {},
        ),
      );
      await settleWith(tester, roster: [_member('u-me'), _coOwner]);

      expect(built, isNotEmpty);
      expect(built, everyElement(_id));
      double top(Finder finder) => tester.getTopLeft(finder).dy;
      double bottom(Finder finder) => tester.getBottomLeft(finder).dy;
      expect(top(find.byKey(sectionKey)), greaterThan(bottom(sharingHeading)));
      expect(top(dangerZone), greaterThan(bottom(find.byKey(sectionKey))));
    });

    testWidgets('its heading reads Your sharing, as a heading', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(harness(sharingSection: section));
      await settleWith(tester);

      expect(
        tester.getSemantics(sharingHeading),
        isSemantics(label: 'Your sharing', isHeader: true),
      );
      // iOS and Android read the level, not the flag (#1101).
      expect(
        tester.getSemantics(sharingHeading).getSemanticsData().headingLevel,
        2,
      );
      handle.dispose();
    });

    testWidgets('every role sees it, a guest too', (tester) async {
      await tester.pumpWidget(harness(sharingSection: section));
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdGuest)],
      );

      expect(sharingHeading, findsOneWidget);
      expect(find.byKey(sectionKey), findsOneWidget);
    });

    testWidgets("no section for a household the server doesn't know yet", (
      tester,
    ) async {
      await tester.pumpWidget(harness(sharingSection: section));
      await settleWith(
        tester,
        household: _household(_id).copyWith(isLocalOnly: true),
      );

      expect(sharingHeading, findsNothing);
      expect(find.byKey(sectionKey), findsNothing);
      expect(built, isEmpty);
    });

    testWidgets('no section where the composition passes none', (
      tester,
    ) async {
      await tester.pumpWidget(harness());
      await settleWith(tester);

      expect(sharingHeading, findsNothing);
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
          sharingSection: (context, id) {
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
    });

    testWidgets("the real section shows the viewer's switch and excluded "
        'games', (tester) async {
      final store = FakeMemberStore()..setRoster(_id, [sharingMember(_id)]);
      final sharing = FakeCollectionSharingRepository(members: store)
        ..store(_id, [excludedGame(_id, 'e-1', 'Brass: Birmingham')]);
      await tester.pumpWidget(
        harness(
          sharingSection: (_, id) => CollectionSharingSection(
            householdId: id,
            repository: sharing,
            households: store,
            sender: FakeSyncOperationSender(),
            currentUserId: 'u-me',
            onExcludeGames: () {},
          ),
        ),
      );
      await settleWith(tester);

      expect(find.text('Share my games with this household'), findsOneWidget);
      expect(find.text('Brass: Birmingham'), findsOneWidget);
      expect(
        find.byKey(CollectionSharingSection.excludeGamesKey),
        findsOneWidget,
      );
    });
  });

  group('its own reads', () {
    testWidgets('while the cache is filling, it shows a spinner', (
      tester,
    ) async {
      status.started();
      await tester.pumpWidget(harness());
      households.add(const []);
      await tester.pump();

      expect(find.byType(BgeLoadingState), findsOneWidget);
      expect(find.text('Household settings'), findsOneWidget);
      expect(find.text(_notFoundCopy), findsNothing);
    });

    testWidgets('a failed read is the screen: an error state whose retry '
        'reads again, and says so while it runs', (tester) async {
      final pass = Completer<void>();
      var passes = 0;
      await tester.pumpWidget(
        harness(
          onRetry: () {
            passes++;
            return pass.future;
          },
        ),
      );
      households.addError(StateError('unauthenticated'));
      await tester.pumpAndSettle();

      expect(find.text('Household settings'), findsOneWidget);
      final error = find.byType(BgeErrorState);
      expect(error, findsOneWidget);
      expect(
        find.descendant(of: error, matching: find.text(_errorCopy)),
        findsOneWidget,
      );
      expect(find.byType(BgeInlineBanner), findsNothing);

      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(passes, 1);
      expect(tester.widget<BgeErrorState>(error).retrying, isTrue);

      pass.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<BgeErrorState>(error).retrying, isFalse);
    });

    testWidgets('a failed read with no retry offers the way back instead', (
      tester,
    ) async {
      var backs = 0;
      await tester.pumpWidget(harness(onBack: (_) => backs++));
      households.addError(StateError('unauthenticated'));
      await tester.pumpAndSettle();

      expect(find.byType(BgeErrorState), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      await tester.tap(find.text('Back to the household'));
      await tester.pump();
      expect(backs, 1);
    });

    testWidgets('a read whose stream has closed offers the way back, not a '
        'retry that could not clear it', (tester) async {
      var passes = 0;
      var backs = 0;
      await tester.pumpWidget(
        harness(
          onBack: (_) => backs++,
          onRetry: () async => passes++,
        ),
      );
      // Scope teardown during a switch: the stream closes having said
      // nothing, and nothing reopens it.
      await households.close();
      await tester.pumpAndSettle();

      expect(find.byType(BgeErrorState), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      await tester.tap(find.text('Back to the household'));
      await tester.pump();
      expect(backs, 1);
      expect(passes, 0);
    });

    testWidgets('a household no longer readable shows the not-found page, '
        'with its way back', (tester) async {
      var backs = 0;
      await tester.pumpWidget(harness(onBack: (_) => backs++));
      await settleWith(tester);
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pump();
      expect(backs, 1);
    });

    testWidgets("the not-found page's button is the way back to the "
        'households, where the composition passes one', (tester) async {
      var backs = 0;
      var toHouseholds = 0;
      await tester.pumpWidget(
        harness(
          onBack: (_) => backs++,
          onBackToHouseholds: (_) => toHouseholds++,
        ),
      );
      await settleWith(tester);
      households.add(const []);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pump();
      expect(toHouseholds, 1);
      expect(backs, 0);
    });

    testWidgets('the reserved create id goes back to the households too', (
      tester,
    ) async {
      var toHouseholds = 0;
      await tester.pumpWidget(
        harness(
          householdId: 'create',
          onBack: (_) {},
          onBackToHouseholds: (_) => toHouseholds++,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(HouseholdDetailScreen.notFoundBackKey));
      await tester.pump();
      expect(toHouseholds, 1);
    });

    FocusNode notFoundHeading(WidgetTester tester) => Focus.of(
      tester.element(find.byKey(HouseholdDetailScreen.notFoundHeadingKey)),
    );

    testWidgets('a not-found page replacing a page that had focus focuses its '
        'heading (#743)', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness(onBack: (_) {}, onEdit: (_, _) {}));
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );
      final row = Focus.of(
        tester.element(
          find.descendant(of: edit, matching: find.byType(Icon)).first,
        ),
      )..requestFocus();
      await tester.pump();
      expect(row.hasPrimaryFocus, isTrue);

      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(notFoundHeading(tester).hasPrimaryFocus, isTrue);
      expect(notFoundHeading(tester).skipTraversal, isTrue);
    });

    testWidgets('a not-found page replacing a page that had no focus does '
        'nothing (#743)', (tester) async {
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(harness(onBack: (_) {}, onEdit: (_, _) {}));
      await settleWith(
        tester,
        roster: [_member('u-me', role: HouseholdRole.householdOwner)],
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(notFoundHeading(tester).hasFocus, isFalse);
    });

    testWidgets('a co-owner deleting the household while the screen is open '
        'shows the not-found page and holds nothing', (tester) async {
      final departures = HouseholdDepartures();
      addTearDown(departures.dispose);
      var notified = 0;
      departures.addListener(() => notified++);
      status.finished(HydrateOutcome.complete);
      await tester.pumpWidget(
        harness(
          onBack: (_) {},
          departures: departures,
          members: _MockMemberRemote(),
          onMembershipChanged: () async {},
        ),
      );
      await settleWith(
        tester,
        roster: [
          _member('u-me', role: HouseholdRole.householdOwner),
          _coOwner,
        ],
      );
      expect(leave, findsOneWidget);

      // The next hydrate no longer lists it.
      households.add(const []);
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      expect(leave, findsNothing);
      expect(departures.isHeld(_id), isFalse);
      expect(departures.hasDeparted(_id), isFalse);
      expect(notified, 0);

      // Gone, it lets go of nothing either.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(notified, 0);
    });

    testWidgets('the reserved create id is not found, and asks nothing', (
      tester,
    ) async {
      await tester.pumpWidget(harness(householdId: 'create'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      verifyNever(repository.watchHouseholds);
    });

    testWidgets('the reserved deleted id is not found, and asks nothing', (
      tester,
    ) async {
      // `/household/deleted/settings` falls through to the id route, as
      // `/household/create/settings` does (#461).
      await tester.pumpWidget(harness(householdId: 'deleted'));
      await tester.pumpAndSettle();

      expect(find.byKey(HouseholdDetailScreen.notFoundKey), findsOneWidget);
      verifyNever(repository.watchHouseholds);
    });
  });

  group('accessibility audit', () {
    late FakeHouseholdInviteRemote invites;
    late FakeMemberStore sharingMembers;
    late FakeCollectionSharingRepository sharing;

    setUp(() {
      // The viewer shares, with one game excluded and one on its way.
      sharingMembers = FakeMemberStore()..setRoster(_id, [sharingMember(_id)]);
      sharing = FakeCollectionSharingRepository(members: sharingMembers)
        ..store(_id, [
          excludedGame(
            _id,
            'e-root',
            'Root',
            platform: 'Board Game Arena',
            state: ExcludedGameState.waitingToExclude,
          ),
          excludedGame(
            _id,
            'e-brass',
            'Brass: Birmingham',
            platform: 'Tabletop',
            reason: 'Too long for game night',
          ),
        ]);
      invites = FakeHouseholdInviteRemote()
        ..onFetchHouseholdInvites = (_, _, _, limit) async =>
            pageOf(const [], limit: limit, total: 2, hasMore: true);
    });

    /// [HouseholdSettingsScreen] as the shell composes it, with every block
    /// passed, so the viewer's role alone decides which show. [started] and
    /// [finished] move the hydrate as it is built, which `auditScreen` does
    /// once per cell. [offline] holds the connection down through a notifier
    /// of the cell's own, which goes with it.
    Widget Function(ThemeData) screen({
      bool started = false,
      HydrateOutcome? finished,
      Future<void> Function()? onRetry,
      bool offline = false,
    }) => (theme) {
      if (started) status.started();
      if (finished != null) status.finished(finished);
      final departures = HouseholdDepartures();
      addTearDown(departures.dispose);
      final notifier = offline ? ValueNotifier(true) : null;
      if (notifier != null) addTearDown(notifier.dispose);
      return harness(
        theme: theme,
        onBack: (_) {},
        onRetry: onRetry,
        departures: departures,
        invites: invites,
        onOpenInvites: (_, _) {},
        onEdit: (_, _) {},
        onInvite: (_, _) {},
        sharingSection: (_, id) => CollectionSharingSection(
          householdId: id,
          repository: sharing,
          households: sharingMembers,
          sender: FakeSyncOperationSender(),
          currentUserId: 'u-me',
          onExcludeGames: () {},
        ),
        members: _MockMemberRemote(),
        onMembershipChanged: () async {},
        offline: notifier,
      );
    };

    Future<void> settleAsOwner(WidgetTester tester) => settleWith(
      tester,
      roster: [
        _member('u-me', role: HouseholdRole.householdOwner),
        _coOwner,
      ],
    );

    void expectOwnersControls(WidgetTester tester) {
      for (final finder in [
        edit,
        invitesEntry,
        sharingHeading,
        find.byKey(CollectionSharingSection.switchKey),
        find.byKey(CollectionSharingSection.rowKey('e-root')),
        find.byKey(CollectionSharingSection.rowKey('e-brass')),
        find.byKey(CollectionSharingSection.excludeGamesKey),
        dangerZone,
        leave,
      ]) {
        expect(finder, findsOneWidget, reason: '$finder');
      }
      expect(find.text('2 awaiting approval'), findsOneWidget);
      expect(tester.widget<ListTile>(leave).enabled, isTrue);
    }

    auditScreen(
      'loading',
      build: screen(started: true),
      settle: false,
      arrange: (tester) async {
        households.add(const []);
        await tester.pump();
        expect(find.byType(BgeLoadingState), findsOneWidget);
      },
    );

    auditScreen(
      'error',
      build: screen(),
      arrange: (tester) async {
        households.addError(StateError('unauthenticated'));
        await tester.pumpAndSettle();
        expect(find.text(_errorCopy), findsOneWidget);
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

    // At 320dp × 2.0 the page runs below the fold, and its end leaves the
    // rows above it half under the top edge, where Flutter's tap-target
    // check skips them. This audits the page in a view tall enough to hold
    // it whole (#50).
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
      'ready as member, with the Invite row',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleWith(
          tester,
          household: _household(_id).copyWith(
            settings: const HouseholdSettings(
              memberInvitePolicy: MemberInvitePolicy.direct,
            ),
          ),
          roster: [_member('u-me'), _coOwner],
        );
        expect(inviteRow, findsOneWidget);
        expect(invitesEntry, findsNothing);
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
            _coOwner,
          ],
        );
        // The fewest blocks: Your sharing and the Danger zone.
        for (final finder in [edit, invitesEntry, inviteRow]) {
          expect(finder, findsNothing, reason: '$finder');
        }
        expect(sharingHeading, findsOneWidget);
        expect(leave, findsOneWidget);
      },
    );

    /// From the owner's page, opens the menu on Brass, an excluded game.
    ///
    /// In a view tall enough to hold the page whole (#50): scrolled to the
    /// row instead, the page leaves the rows above it half under the top
    /// edge, where Flutter's tap-target check fails them at their clipped
    /// size.
    Future<void> openExcludedMenu(WidgetTester tester) async {
      final actions = find.byKey(
        CollectionSharingSection.rowActionsKey('e-brass'),
      );
      await useWholePage(tester);
      expectWholePage(tester);
      await tester.tap(actions);
      await tester.pumpAndSettle();
      for (final key in [
        CollectionSharingSection.editReasonKey,
        CollectionSharingSection.putBackKey,
      ]) {
        expect(find.byKey(key).hitTestable(), findsOneWidget, reason: '$key');
        expect(
          tester.widget<MenuItemButton>(find.byKey(key)).onPressed,
          isNotNull,
          reason: '$key',
        );
      }
    }

    // Every item is a queued write, so the menu is the same offline (#493).
    for (final offline in [false, true]) {
      auditScreen(
        'excluded game menu open${offline ? ', offline' : ''}',
        build: screen(finished: HydrateOutcome.complete, offline: offline),
        arrange: (tester) async {
          await settleAsOwner(tester);
          await openExcludedMenu(tester);
        },
      );
    }

    auditScreen(
      'exclusion reason popup',
      build: screen(finished: HydrateOutcome.complete),
      arrange: (tester) async {
        await settleAsOwner(tester);
        await openExcludedMenu(tester);
        await tester.tap(find.byKey(CollectionSharingSection.editReasonKey));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          find.text('Reason for excluding Brass: Birmingham'),
          findsOneWidget,
        );
      },
    );

    auditScreen(
      'sharing switch waiting to sync',
      build: screen(finished: HydrateOutcome.complete, offline: true),
      arrange: (tester) async {
        await settleAsOwner(tester);
        final toggle = find.byKey(CollectionSharingSection.switchKey);
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: toggle, matching: find.text('Waiting to sync')),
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
