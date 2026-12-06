import 'dart:async';

import 'package:bge_test_support/session.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:events/events.dart';
import 'package:events/l10n/events_localizations.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart' show BlocProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:game_filters/game_filters.dart' show GameFiltersLocalizations;
import 'package:interfaces/repositories.dart';
import 'package:invites/invites.dart' show InvitesLocalizations;
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/event_list_items.dart';
import '../support/fake_event_invite_server.dart';
import '../support/fake_event_remote.dart';

class _MockEventRepository extends Mock implements EventRepository {}

const _onlineOnlyCopy = "Available when you're online";
const _membersOffCopy = 'The host has turned off invites from members.';
const _refusedCopy = "You can't invite them to this event.";
const _noLongerCopy =
    'You can no longer invite people to this event. Nothing was sent.';
const _alreadySettledCopy = 'That invite was already answered or ended.';
const _listFailedCopy = "Couldn't load the invites.";

/// The roles a host, a co-host and a household owner or admin may offer.
const List<EventRole> _everyRole = [
  EventRole.participant,
  EventRole.guest,
  EventRole.spectator,
  EventRole.coHost,
  EventRole.organizer,
  EventRole.moderator,
];

/// Event `e-1`, Scheduled, in [householdId]'s household where one is given.
Event _event({String? householdId}) => item(
  'e-1',
  title: 'Catan night',
  householdId: householdId,
).event.copyWith(status: EventStatus.scheduled);

/// A confirmed date of `e-1` ahead of the test's clock.
EventOccurrence _ahead() =>
    confirmed('o-1', DateTime(2026, 11, 6, 19)).copyWith(eventId: 'e-1');

/// `e-1`'s rules, with members' invites on or off.
EventPolicy _policy({required bool allowMemberInvites}) => EventPolicy(
  id: 'p-1',
  eventId: 'e-1',
  allowMemberInvites: allowMemberInvites,
  allowGuestInvites: false,
  restrictToGameCategories: false,
  requireHostApprovalToJoin: false,
  allowSpectators: false,
  strictCapacity: false,
  gameAdditionMode: GameAdditionMode.direct,
  restrictToAttendeePool: false,
  voteThresholdType: VoteThresholdType.simpleMajority,
  voteQuorumType: VoteQuorumType.none,
  voteEligibility: VoteEligibility.allAttendees,
  interestedWeight: InterestedWeight.asAbstain,
  createdAt: kItemInstant,
  updatedAt: kItemInstant,
);

/// The viewer's own row on `e-1`, `att-me`, the user `user-me`, named Me,
/// holding [role] and going.
EventAttendee _me(EventRole role) => attendance(
  EventParticipationStatus.attending,
).copyWith(eventId: 'e-1', displayName: 'Me', role: role);

/// Ada, a participant who is going.
EventAttendee _ada() => EventAttendee(
  id: 'att-2',
  eventId: 'e-1',
  userId: 'user-ada',
  displayName: 'Ada',
  role: EventRole.participant,
  status: EventParticipationStatus.attending,
  createdAt: kItemInstant,
  updatedAt: kItemInstant,
);

/// `e-1` as the cache holds it for a viewer holding [role] on it, beside
/// Ada, or for one who doesn't attend, with no roster shown, when [role] is
/// null.
EventDetail _viewed({
  EventRole? role = EventRole.host,
  EventPolicy? policy,
  String? householdId,
}) => EventDetail(
  snapshot: EventSnapshot(
    event: _event(householdId: householdId),
    occurrences: [_ahead()],
    attendees: role == null ? const [] : [_me(role), _ada()],
    policy: policy,
  ),
  attendance: role == null ? null : _me(role),
);

/// [detail] with its event in [status].
EventDetail _in(EventStatus status, EventDetail detail) => EventDetail(
  snapshot: detail.snapshot.copyWith(
    event: detail.snapshot.event.copyWith(status: status),
  ),
  attendance: detail.attendance,
);

/// Whom the invite page answers with in these tests.
EventInviteRequest _cy({
  EventRole role = EventRole.participant,
  String? message,
}) => EventInviteRequest(
  userId: 'user-cy',
  name: 'Cy',
  role: role,
  message: message,
);

/// The invite the server answers a send, a revoke or a withdraw with.
PartyInvite _answer(
  String id, {
  HouseholdInviteStatus status = HouseholdInviteStatus.pending,
}) => eventInviteRow(id, inviterId: 'user-me', status: status);

typedef _OpenInvite = Future<EventInviteRequest?> Function(
  BuildContext context,
  InviteToEventArgs args,
);

/// The event screen's invites (#1119): who sees Invite, what it sends and
/// how each end is said, and the open invites a host may list, revoke and
/// withdraw.
void main() {
  // Local, as the device's clock reads it.
  final now = DateTime(2026, 10, 23, 18);

  late _MockEventRepository repository;
  late StreamController<EventDetail?> cache;
  late FakeSessionLease lease;
  late FakeEventInviteServer server;

  /// What the cache holds, and what the server's next read answers.
  late EventDetail cached;
  late EventDetail served;

  setUpAll(() {
    registerFallbackValue(_viewed().snapshot);
    registerFallbackValue(EventAccessSource.read);
    registerFallbackValue(_ada());
  });

  setUp(() {
    repository = _MockEventRepository();
    cache = StreamController<EventDetail?>.broadcast();
    lease = FakeSessionLease();
    server = FakeEventInviteServer()..listing(const []);
    when(() => repository.watchEvent(any())).thenAnswer((_) => cache.stream);
    // A read's answer reaches the screen through the cache, as it does in
    // the app.
    when(
      () => repository.cacheEvent(any(), source: any(named: 'source')),
    ).thenAnswer((invocation) async {
      final snapshot = invocation.positionalArguments.first as EventSnapshot;
      cached = EventDetail(snapshot: snapshot, attendance: cached.attendance);
      cache.add(cached);
      return true;
    });
    when(() => repository.lastWrite(any())).thenAnswer((_) async => 7);
    when(
      () => repository.forgetEvent(any(), lastWrite: any(named: 'lastWrite')),
    ).thenAnswer((_) async => true);
  });

  tearDown(() {
    unawaited(cache.close());
  });

  /// A server whose reads answer [served].
  FakeEventRemote reading() => FakeEventRemote.detail(
    (_) => served.snapshot,
    summary: (_) => const AvailabilitySummary(occurrences: []),
    pool: (_) => const [],
    nominations: (_) => const [],
  );

  Widget harness({
    FakeEventRemote? remote,
    bool inviteRemote = true,
    bool partyInvites = true,
    String? viewerUserId = 'user-me',
    String? Function()? viewer,
    Future<HouseholdRole?> Function(String householdId)? householdRole,
    _OpenInvite? onInvite,
    ThemeData? theme,
    ValueListenable<bool>? offline,
    Future<bool> Function()? confirmSession,
  }) => MaterialApp(
    theme: theme ?? BgeTheme.light(),
    locale: const Locale('en', 'US'),
    localizationsDelegates: const [
      ...EventsLocalizations.localizationsDelegates,
      GameFiltersLocalizations.delegate,
      // An invite's row words its expiry as every invite list does.
      InvitesLocalizations.delegate,
    ],
    supportedLocales: EventsLocalizations.supportedLocales,
    builder: (context, child) {
      if (offline == null) return child!;
      return ValueListenableBuilder<bool>(
        valueListenable: offline,
        child: child,
        builder: (context, isOffline, app) => BgeConnectivityScope(
          offline: isOffline,
          noticeShowing: isOffline,
          onlineOnlyReason: _onlineOnlyCopy,
          child: app!,
        ),
      );
    },
    home: EventDetailScreen(
      eventId: 'e-1',
      repository: repository,
      session: lease,
      remote: remote ?? reading(),
      confirmSession: confirmSession,
      inviteRemote: inviteRemote ? server : null,
      partyInvites: partyInvites ? server : null,
      // Who is looking, asked for as the shell answers it: [viewer], or
      // [viewerUserId] from the start, or nobody to ask.
      viewerUserId:
          viewer ?? (viewerUserId == null ? null : () => viewerUserId),
      householdRole: householdRole,
      onBack: (_) {},
      onInvite: onInvite,
      now: () => now,
    ),
  );

  /// Lets a bloc's state reach the screen.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  /// Fixed pumps, not pumpAndSettle: a busy row's spinner never settles.
  /// Long enough for a dialog, a page or a banner's reveal to finish moving.
  Future<void> animate(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  /// Shows [detail] as the cache's answer and as the server's, and lets the
  /// open's reads end: the event's and, where the viewer may list them, the
  /// invites'.
  Future<void> show(
    WidgetTester tester,
    EventDetail detail, {
    FakeEventRemote? remote,
    bool inviteRemote = true,
    bool partyInvites = true,
    String? viewerUserId = 'user-me',
    String? Function()? viewer,
    Future<HouseholdRole?> Function(String householdId)? householdRole,
    _OpenInvite? onInvite,
    ValueListenable<bool>? offline,
    Future<bool> Function()? confirmSession,
  }) async {
    cached = detail;
    served = detail;
    await tester.pumpWidget(
      harness(
        confirmSession: confirmSession,
        remote: remote,
        inviteRemote: inviteRemote,
        partyInvites: partyInvites,
        viewerUserId: viewerUserId,
        viewer: viewer,
        householdRole: householdRole,
        onInvite: onInvite,
        offline: offline,
      ),
    );
    cache.add(detail);
    await settle(tester);
    await settle(tester);
  }

  Finder invite() => find.byKey(EventDetailScreen.inviteKey);
  Finder section() => find.byKey(EventDetailScreen.invitesKey);
  Finder rowOf(String id) => find.byKey(EventDetailScreen.inviteRowKey(id));
  Finder revokeOf(String id) =>
      find.byKey(EventDetailScreen.inviteRevokeKey(id));
  Finder withdrawOf(String id) =>
      find.byKey(EventDetailScreen.inviteWithdrawKey(id));
  Finder inSection(String text) =>
      find.descendant(of: section(), matching: find.text(text));

  // The banner sits in the page's header, which `find` counts as offstage
  // until its reveal has scrolled it into view.
  Finder outcome() =>
      find.byKey(EventDetailScreen.inviteOutcomeKey, skipOffstage: false);
  Finder inOutcome(String text) => find.descendant(
    of: outcome(),
    matching: find.text(text, skipOffstage: false),
    skipOffstage: false,
  );
  Finder dismiss() => find.byKey(
    EventDetailScreen.inviteOutcomeDismissKey,
    skipOffstage: false,
  );
  BgeBannerTone toneOf(WidgetTester tester) =>
      tester.widget<BgeInlineBanner>(outcome()).tone;

  /// The live region saying [text], found in the semantics tree: what a
  /// screen reader hears, whether or not the banner is on screen yet.
  SemanticsFinder liveRegionSaying(String text) =>
      find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return data.flagsCollection.isLiveRegion && data.label.contains(text);
      }, describeMatch: (_) => 'a live region saying "$text"');

  /// Presses [finder], scrolled into view first, and lets what it starts
  /// land.
  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await animate(tester);
  }

  /// The focus of the control [finder] finds, read from the words it draws.
  FocusNode focusOf(WidgetTester tester, Finder finder) => Focus.of(
    tester.element(
      find.descendant(of: finder, matching: find.byType(RichText)).first,
    ),
  );

  group('who sees Invite', () {
    testWidgets('a participant sees Invite while allowMemberInvites is on, '
        'and not when off', (tester) async {
      final on = _viewed(
        role: EventRole.participant,
        policy: _policy(allowMemberInvites: true),
      );
      await show(tester, on, onInvite: (_, _) async => null);

      expect(invite(), findsOneWidget);
      expect(
        find.descendant(of: invite(), matching: find.text('Invite')),
        findsOneWidget,
      );

      // The host turns it off, and a sync brings the policy.
      cache.add(
        _viewed(
          role: EventRole.participant,
          policy: _policy(allowMemberInvites: false),
        ),
      );
      await settle(tester);
      expect(invite(), findsNothing);

      // A policy this viewer was served none of reads as on, the server's
      // default.
      cache.add(_viewed(role: EventRole.participant));
      await settle(tester);
      expect(invite(), findsOneWidget);
    });

    testWidgets('a moderator sees no Invite', (tester) async {
      await show(
        tester,
        _viewed(role: EventRole.moderator),
        onInvite: (_, _) async => null,
      );

      expect(invite(), findsNothing);
      // They still reach the roster, whose menus the same role table gives.
      expect(
        find.byKey(EventDetailScreen.attendeeMenuKey('att-2')),
        findsOneWidget,
      );
    });

    testWidgets('a household admin with an empty roster still sees Invite', (
      tester,
    ) async {
      final opened = <InviteToEventArgs>[];
      await show(
        tester,
        _viewed(role: null, householdId: 'h-1'),
        householdRole: (_) async => HouseholdRole.householdAdmin,
        onInvite: (_, args) async {
          opened.add(args);
          return null;
        },
      );

      // No roster is shown to them, and they aren't on it.
      expect(
        find.text("You can't see who's coming to this event."),
        findsOneWidget,
      );
      expect(invite(), findsOneWidget);

      await press(tester, invite());
      expect(opened.single.roles, _everyRole);
    });

    testWidgets('a guest and a spectator see no Invite', (tester) async {
      for (final role in [EventRole.guest, EventRole.spectator]) {
        await show(
          tester,
          _viewed(role: role),
          onInvite: (_, _) async => null,
        );
        expect(invite(), findsNothing, reason: role.name);
        await tester.pumpWidget(const SizedBox.shrink());
        await settle(tester);
      }
    });

    testWidgets('no Invite on a cancelled or an archived event, whose host '
        'still sees its open invites', (tester) async {
      // The server would take the invite, and seat whoever accepted it on
      // an event that is off.
      server.listing([eventInviteRow('theirs', inviterId: 'user-bo')]);
      for (final status in [EventStatus.cancelled, EventStatus.archived]) {
        await show(
          tester,
          _in(status, _viewed()),
          onInvite: (_, _) async => null,
        );

        expect(invite(), findsNothing, reason: status.name);
        // What is open can still be revoked.
        expect(section(), findsOneWidget, reason: status.name);
        expect(revokeOf('theirs'), findsOneWidget, reason: status.name);
        await tester.pumpWidget(const SizedBox.shrink());
        await settle(tester);
      }
    });

    testWidgets('no Invite without a way to the page, or without either '
        'invite client', (tester) async {
      await show(tester, _viewed());
      expect(invite(), findsNothing);
      // The list still shows: it needs no page.
      expect(section(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);

      await show(
        tester,
        _viewed(),
        inviteRemote: false,
        onInvite: (_, _) async => null,
      );
      expect(invite(), findsNothing);
      expect(section(), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);

      await show(
        tester,
        _viewed(),
        partyInvites: false,
        onInvite: (_, _) async => null,
      );
      expect(invite(), findsNothing);
      expect(section(), findsNothing);
      expect(server.calls, hasLength(1), reason: 'the first screen read once');
    });

    testWidgets('Invite sits under the viewer own answer, over the roster', (
      tester,
    ) async {
      await show(tester, _viewed(), onInvite: (_, _) async => null);

      expect(
        tester.getTopLeft(invite()).dy,
        greaterThan(
          tester
              .getBottomLeft(
                find.byKey(
                  EventDetailScreen.rsvpAnswerKey(
                    EventParticipationStatus.attending,
                  ),
                ),
              )
              .dy,
        ),
      );
      expect(
        tester.getBottomLeft(invite()).dy,
        lessThan(
          tester
              .getTopLeft(
                find.byKey(
                  EventDetailScreen.attendeeGroupKey(
                    EventParticipationStatus.attending,
                  ),
                ),
              )
              .dy,
        ),
      );
    });
  });

  group('sending an invite', () {
    testWidgets('Invite opens the page with the roles the viewer may offer, '
        'and sends what it answers', (tester) async {
      final opened = <InviteToEventArgs>[];
      // The list holds the invite only once it is sent.
      server.onSend = (_, _) async {
        server.listing([_answer('i-new')]);
        return _answer('i-new');
      };
      await show(
        tester,
        _viewed(),
        onInvite: (_, args) async {
          opened.add(args);
          return _cy(role: EventRole.guest, message: 'Bring snacks');
        },
      );
      final remote =
          tester
                  .widget<EventDetailScreen>(find.byType(EventDetailScreen))
                  .remote!
              as FakeEventRemote;
      final eventReads = remote.detailRequests.length;
      expect(server.reads, hasLength(1));
      expect(rowOf('i-new'), findsNothing);

      await press(tester, invite());

      expect(opened, [const InviteToEventArgs(roles: _everyRole)]);
      expect(server.writes, ['send(e-1, user-cy)']);
      expect(server.drafts.single.role, EventRole.guest);
      expect(server.drafts.single.message, 'Bring snacks');
      expect(inOutcome('Invite sent to Cy.'), findsOneWidget);
      expect(liveRegionSaying('Invite sent to Cy.'), findsOne);
      expect(toneOf(tester), BgeBannerTone.success);
      // The list shows the new invite; the event itself isn't read again,
      // since an invite changes nothing the cache holds.
      expect(server.reads, hasLength(2));
      expect(rowOf('i-new'), findsOneWidget);
      expect(remote.detailRequests, hasLength(eventReads));
    });

    testWidgets('an organizer is offered participant, guest and spectator, '
        'and a participant participant alone', (tester) async {
      final opened = <InviteToEventArgs>[];
      Future<EventInviteRequest?> open(
        BuildContext _,
        InviteToEventArgs args,
      ) async {
        opened.add(args);
        return null;
      }

      await show(tester, _viewed(role: EventRole.organizer), onInvite: open);
      await press(tester, invite());
      expect(opened.last.roles, [
        EventRole.participant,
        EventRole.guest,
        EventRole.spectator,
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);

      await show(tester, _viewed(role: EventRole.participant), onInvite: open);
      await press(tester, invite());
      expect(opened.last.roles, [EventRole.participant]);
    });

    testWidgets('back from the page sends nothing and says nothing', (
      tester,
    ) async {
      await show(tester, _viewed(), onInvite: (_, _) async => null);

      await press(tester, invite());

      expect(server.writes, isEmpty);
      expect(outcome(), findsNothing);
      // Let go at once: nothing went out.
      expect(
        find.descendant(of: invite(), matching: find.text('Invite')),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(invite()).onPressed, isNotNull);
    });

    testWidgets('someone already on the roster is still sent: the server '
        'answers for them', (tester) async {
      server.onSend = (_, _) async => throw inviteRefused(409);
      await show(
        tester,
        _viewed(),
        onInvite: (_, _) async => const EventInviteRequest(
          userId: 'user-ada',
          name: 'Ada',
          role: EventRole.participant,
        ),
      );

      await press(tester, invite());

      expect(server.writes, ['send(e-1, user-ada)']);
      expect(
        inOutcome("They're already coming, or already invited."),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.warning);
      // Someone else's invite to them would now show.
      expect(server.reads, hasLength(2));
    });

    testWidgets('a role taken away while the page is open sends nothing, and '
        'says so', (tester) async {
      final picked = Completer<EventInviteRequest?>();
      await show(tester, _viewed(), onInvite: (_, _) => picked.future);

      await press(tester, invite());
      // A sync demotes the viewer while the page is open: an organizer may
      // not offer a co-host's seat.
      cache.add(_viewed(role: EventRole.organizer));
      await settle(tester);
      picked.complete(_cy(role: EventRole.coHost));
      await animate(tester);

      // About the role, not the person: Cy can still be invited as a
      // participant.
      const copy =
          'You can no longer invite someone to be a co-host. Nothing was '
          'sent.';
      expect(server.writes, isEmpty);
      expect(inOutcome(copy), findsOneWidget);
      expect(liveRegionSaying(copy), findsOne);
      expect(toneOf(tester), BgeBannerTone.warning);
      // Let go: nothing went out.
      expect(tester.widget<TextButton>(invite()).onPressed, isNotNull);
    });

    testWidgets('an event cancelled while the page is open sends nothing, '
        'and says so', (tester) async {
      final picked = Completer<EventInviteRequest?>();
      await show(tester, _viewed(), onInvite: (_, _) => picked.future);

      await press(tester, invite());
      cache.add(_in(EventStatus.cancelled, _viewed()));
      await settle(tester);
      picked.complete(_cy());
      await animate(tester);

      // No role is left to offer, so it names none.
      expect(server.writes, isEmpty);
      expect(inOutcome(_noLongerCopy), findsOneWidget);
      expect(liveRegionSaying(_noLongerCopy), findsOne);
      expect(toneOf(tester), BgeBannerTone.warning);
      expect(invite(), findsNothing);
    });

    testWidgets('a read still running as the page closes is waited for: a '
        'cancellation it brings sends nothing', (tester) async {
      Completer<EventSnapshot>? held;
      final remote = FakeEventRemote.detail(
        (_) => held?.future ?? served.snapshot,
        summary: (_) => const AvailabilitySummary(occurrences: []),
        pool: (_) => const [],
        nominations: (_) => const [],
      );
      final picked = Completer<EventInviteRequest?>();
      await show(
        tester,
        _viewed(),
        remote: remote,
        onInvite: (_, _) => picked.future,
      );

      await press(tester, invite());
      // A read starts while the page is open, and the host cancels the
      // event on another device before it is answered.
      held = Completer<EventSnapshot>();
      BlocProvider.of<EventDetailBloc>(
        tester.element(invite()),
      ).add(const EventDetailRetryRequested());
      await settle(tester);
      picked.complete(_cy());
      await animate(tester);
      expect(server.writes, isEmpty);

      held.complete(_in(EventStatus.cancelled, _viewed()).snapshot);
      await animate(tester);

      expect(server.writes, isEmpty);
      expect(inOutcome(_noLongerCopy), findsOneWidget);
      expect(invite(), findsNothing);
    });

    testWidgets('a send waits for a read still running, and goes once it '
        'ends with the role still offered', (tester) async {
      Completer<EventSnapshot>? held;
      final remote = FakeEventRemote.detail(
        (_) => held?.future ?? served.snapshot,
        summary: (_) => const AvailabilitySummary(occurrences: []),
        pool: (_) => const [],
        nominations: (_) => const [],
      );
      server.onSend = (_, _) async => _answer('i-new');
      final picked = Completer<EventInviteRequest?>();
      await show(
        tester,
        _viewed(),
        remote: remote,
        onInvite: (_, _) => picked.future,
      );

      await press(tester, invite());
      held = Completer<EventSnapshot>();
      BlocProvider.of<EventDetailBloc>(
        tester.element(invite()),
      ).add(const EventDetailRetryRequested());
      await settle(tester);
      picked.complete(_cy());
      await animate(tester);
      expect(server.writes, isEmpty);

      held.complete(served.snapshot);
      await animate(tester);

      expect(server.writes, ['send(e-1, user-cy)']);
      expect(inOutcome('Invite sent to Cy.'), findsOneWidget);
    });

    testWidgets('an event that left while the page was open sends nothing', (
      tester,
    ) async {
      final picked = Completer<EventInviteRequest?>();
      await show(tester, _viewed(), onInvite: (_, _) => picked.future);

      await press(tester, invite());
      cache.add(null);
      await settle(tester);
      picked.complete(_cy());
      await animate(tester);

      expect(server.writes, isEmpty);
    });

    testWidgets('a MEMBER_INVITES_OFF refusal shows its banner and re-reads '
        'the event', (tester) async {
      server.onSend = (_, _) async => throw inviteRefused(
        403,
        code: InviteRefusedException.memberInvitesOff,
      );
      final remote = reading();
      await show(
        tester,
        _viewed(
          role: EventRole.participant,
          policy: _policy(allowMemberInvites: true),
        ),
        remote: remote,
        onInvite: (_, _) async => _cy(),
      );
      final eventReads = remote.detailRequests.length;
      // The host turned it off on another device: the server knows, the
      // cache doesn't yet.
      served = _viewed(
        role: EventRole.participant,
        policy: _policy(allowMemberInvites: false),
      );

      await press(tester, invite());

      expect(server.writes, ['send(e-1, user-cy)']);
      expect(inOutcome(_membersOffCopy), findsOneWidget);
      expect(liveRegionSaying(_membersOffCopy), findsOne);
      expect(toneOf(tester), BgeBannerTone.warning);
      // The read brings the policy, and the button goes with it.
      expect(remote.detailRequests, hasLength(eventReads + 1));
      expect(invite(), findsNothing);
      // The banner outlasts the button it answered.
      expect(inOutcome(_membersOffCopy), findsOneWidget);
    });

    testWidgets("a send's 404 says so and reads the event again, under the "
        'banner that stays', (tester) async {
      const goneCopy = 'This event or person is no longer available.';
      server.onSend = (_, _) async => throw inviteRefused(404);
      final remote = reading();
      await show(
        tester,
        _viewed(),
        remote: remote,
        onInvite: (_, _) async => _cy(),
      );
      final eventReads = remote.detailRequests.length;

      await press(tester, invite());

      expect(server.writes, ['send(e-1, user-cy)']);
      expect(inOutcome(goneCopy), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.warning);
      // Whether it was the event that went is the read's to say.
      expect(remote.detailRequests, hasLength(eventReads + 1));
      expect(inOutcome(goneCopy), findsOneWidget);
    });

    testWidgets('another 403 says so and reads the event again: the '
        "viewer's role may have gone", (tester) async {
      server.onSend = (_, _) async => throw inviteRefused(403);
      final remote = reading();
      await show(
        tester,
        _viewed(),
        remote: remote,
        onInvite: (_, _) async => _cy(),
      );
      final eventReads = remote.detailRequests.length;

      await press(tester, invite());

      expect(server.writes, ['send(e-1, user-cy)']);
      expect(inOutcome(_refusedCopy), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.warning);
      // Demoted on another device, say: the read brings the role.
      expect(remote.detailRequests, hasLength(eventReads + 1));
      expect(inOutcome(_refusedCopy), findsOneWidget);
    });

    group('each other end has its copy and tone', () {
      final ends =
          <({String name, Object error, String copy, BgeBannerTone tone})>[
            (
              name: '402',
              error: inviteRefused(
                402,
                code: InviteRefusedException.quotaExceeded,
              ),
              copy:
                  "You've reached today's limit on event invites. Try again "
                  'tomorrow.',
              tone: BgeBannerTone.warning,
            ),
            (
              name: 'no answer',
              error: inviteOffline(),
              copy: "Couldn't reach the server. Try again.",
              tone: BgeBannerTone.error,
            ),
            (
              name: 'anything else',
              error: StateError('unreadable'),
              copy: 'Something went wrong on the server. Try again later.',
              tone: BgeBannerTone.error,
            ),
          ];

      for (final end in ends) {
        testWidgets('${end.name}: ${end.copy}', (tester) async {
          server.onSend = (_, _) async =>
              Error.throwWithStackTrace(end.error, StackTrace.current);
          final remote = reading();
          await show(
            tester,
            _viewed(),
            remote: remote,
            onInvite: (_, _) async => _cy(),
          );
          final eventReads = remote.detailRequests.length;

          await press(tester, invite());

          expect(inOutcome(end.copy), findsOneWidget);
          expect(toneOf(tester), end.tone);
          // Only a 403 or a 404 reads the event again.
          expect(remote.detailRequests, hasLength(eventReads));
          expect(invite(), findsOneWidget);
        });
      }
    });

    testWidgets('a send still out when a sync takes the list away is still '
        'heard: Invite stays held, and its banner shows, but the section '
        'goes at once', (tester) async {
      final sent = Completer<PartyInvite>();
      server
        ..onSend = ((_, _) => sent.future)
        ..listing([eventInviteRow('i-1', inviterId: 'user-bo')]);
      await show(tester, _viewed(), onInvite: (_, _) async => _cy());
      expect(section(), findsOneWidget);
      Finder showing(String label) =>
          find.descendant(of: invite(), matching: find.text(label));

      await press(tester, invite());
      expect(server.writes, ['send(e-1, user-cy)']);
      // An organizer invites, but doesn't list the invites.
      cache.add(_viewed(role: EventRole.organizer));
      await animate(tester);
      expect(showing('Inviting…'), findsOneWidget);
      // Its rows' Revoke would be refused now.
      expect(section(), findsNothing);

      sent.complete(_answer('i-new'));
      await animate(tester);

      expect(inOutcome('Invite sent to Cy.'), findsOneWidget);
      expect(section(), findsNothing);
      expect(showing('Invite'), findsOneWidget);
    });

    testWidgets('a session that is no longer the viewer sends nothing, and '
        'says it went wrong', (tester) async {
      var holds = true;
      server.onSend = (_, _) async => _answer('i-new');
      await show(
        tester,
        _viewed(),
        onInvite: (_, _) async => _cy(),
        confirmSession: () async => holds,
      );
      // Another tab signed in as someone else.
      holds = false;

      await press(tester, invite());

      expect(server.writes, isEmpty);
      expect(
        inOutcome('Something went wrong on the server. Try again later.'),
        findsOneWidget,
      );
    });

    testWidgets('an event cancelled while the session check is out sends '
        'nothing, and says so', (tester) async {
      // Answers at once until the test holds it.
      Completer<bool>? held;
      server.onSend = (_, _) async => _answer('i-new');
      await show(
        tester,
        _viewed(),
        onInvite: (_, _) async => _cy(),
        confirmSession: () => held?.future ?? Future.value(true),
      );
      final check = held = Completer<bool>();

      await press(tester, invite());
      expect(
        find.descendant(of: invite(), matching: find.text('Inviting…')),
        findsOneWidget,
      );
      // A sync brings the event's cancellation before the check answers.
      cache.add(_in(EventStatus.cancelled, _viewed()));
      await settle(tester);
      check.complete(true);
      await animate(tester);

      expect(server.writes, isEmpty);
      expect(inOutcome(_noLongerCopy), findsOneWidget);
    });

    testWidgets('Dismiss clears the banner', (tester) async {
      server.onSend = (_, _) async => _answer('i-new');
      await show(tester, _viewed(), onInvite: (_, _) async => _cy());
      await press(tester, invite());
      expect(outcome(), findsOneWidget);

      await press(tester, dismiss());

      expect(outcome(), findsNothing);
    });

    testWidgets('Invite keeps its focus through its own send, saying it is '
        'inviting', (tester) async {
      final handle = tester.ensureSemantics();
      final sent = Completer<PartyInvite>();
      server.onSend = (_, _) => sent.future;
      await show(tester, _viewed(), onInvite: (_, _) async => _cy());
      Finder showing(String label) =>
          find.descendant(of: invite(), matching: find.text(label));

      // From the keyboard: the page hands the focus back to the button as
      // it closes, and a disabled button would drop it (#607).
      await tester.ensureVisible(invite());
      await tester.pump();
      final focus = tester.widget<TextButton>(invite()).focusNode!
        ..requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);

      expect(server.writes, hasLength(1));
      expect(focus.hasPrimaryFocus, isTrue);
      expect(showing('Inviting…'), findsOneWidget);
      expect(
        tester.getSemantics(invite()),
        isSemantics(label: 'Inviting…', isEnabled: false, isFocused: true),
      );
      // A press meanwhile sends nothing more.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(server.writes, hasLength(1));

      sent.complete(_answer('i-new'));
      await animate(tester);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(showing('Invite'), findsOneWidget);
      expect(tester.widget<TextButton>(invite()).onPressed, isNotNull);
      handle.dispose();
    });

    testWidgets('Invite waits for another request, and not for a read', (
      tester,
    ) async {
      when(
        () => repository.cacheAttendee(any()),
      ).thenAnswer((_) async => true);
      final written = Completer<EventAttendee>();
      Completer<EventSnapshot>? held;
      final remote = FakeEventRemote.detail(
        (_) => held?.future ?? served.snapshot,
        rsvp: (_) => written.future,
        summary: (_) => const AvailabilitySummary(occurrences: []),
        pool: (_) => const [],
        nominations: (_) => const [],
      );
      await show(
        tester,
        _viewed(),
        remote: remote,
        onInvite: (_, _) async => null,
      );
      TextButton button() => tester.widget<TextButton>(invite());
      expect(button().onPressed, isNotNull);

      // Another request is out: Ada's answer, set from her row's menu.
      await press(
        tester,
        find.byKey(EventDetailScreen.attendeeMenuKey('att-2')),
      );
      await press(
        tester,
        find.byKey(EventDetailScreen.attendeeActionKey('att-2', 'maybe')),
      );
      expect(remote.rsvps, hasLength(1));
      expect(button().onPressed, isNull);

      // Its done starts a read of the event, which holds the roster's
      // controls and not Invite: an invite writes nothing a read could put
      // back.
      final reads = remote.detailRequests.length;
      held = Completer<EventSnapshot>();
      written.complete(
        _ada().copyWith(status: EventParticipationStatus.maybe),
      );
      await animate(tester);
      expect(remote.detailRequests, hasLength(reads + 1));
      expect(button().onPressed, isNotNull);

      held.complete(served.snapshot);
      await animate(tester);
      expect(button().onPressed, isNotNull);
    });

    testWidgets('focus on Invite goes to Dismiss when members invites are '
        'turned off under it', (tester) async {
      server.onSend = (_, _) async => throw inviteRefused(
        403,
        code: InviteRefusedException.memberInvitesOff,
      );
      await show(
        tester,
        _viewed(
          role: EventRole.participant,
          policy: _policy(allowMemberInvites: true),
        ),
        onInvite: (_, _) async => _cy(),
      );
      served = _viewed(
        role: EventRole.participant,
        policy: _policy(allowMemberInvites: false),
      );

      await tester.ensureVisible(invite());
      await tester.pump();
      tester.widget<TextButton>(invite()).focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);
      await animate(tester);

      expect(invite(), findsNothing);
      // Not to whatever the page focused before it, which another press of
      // Enter would press.
      expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);
    });
  });

  group('the open invites', () {
    /// Mine, which the viewer sent, and Bo's, which someone else did.
    List<PartyInvite> both() => [
      eventInviteRow('mine', inviterId: 'user-me'),
      eventInviteRow('theirs', inviterId: 'user-bo'),
    ];

    /// A full first page, `a0` to `a24`: the list asks for the page after
    /// the rows it holds, so a short page is its last.
    List<PartyInvite> firstPage() => [
      for (var i = 0; i < EventInviteRemoteDataSource.defaultPageSize; i++)
        eventInviteRow('a$i', inviterId: 'user-bo'),
    ];

    testWidgets('the host sees the open invites section; a participant does '
        'not and sends no list request', (tester) async {
      server.listing(both());
      await show(tester, _viewed());

      expect(section(), findsOneWidget);
      expect(inSection('Invites'), findsOneWidget);
      expect(rowOf('mine'), findsOneWidget);
      expect(rowOf('theirs'), findsOneWidget);
      expect(server.reads, hasLength(1));
      expect(server.reads.single, startsWith('fetchEventInvites(e-1, '));
      // Directly after who's coming.
      expect(
        tester.getTopLeft(section()).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.byKey(EventDetailScreen.attendeesKey)).dy,
        ),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
      server.calls.clear();
      await show(
        tester,
        _viewed(role: EventRole.participant),
        onInvite: (_, _) async => null,
      );

      expect(section(), findsNothing);
      expect(server.calls, isEmpty);
    });

    testWidgets('an organizer invites but sees no list', (tester) async {
      await show(
        tester,
        _viewed(role: EventRole.organizer),
        onInvite: (_, _) async => null,
      );

      expect(invite(), findsOneWidget);
      expect(section(), findsNothing);
      expect(server.calls, isEmpty);
    });

    testWidgets('each row shows who is invited, the role, who invited them '
        'and when it expires, as one node', (tester) async {
      final handle = tester.ensureSemantics();
      server.listing([
        eventInviteRow('theirs', inviterId: 'user-bo'),
        eventInviteRow(
          'old',
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.expired,
        ),
      ]);
      await show(tester, _viewed());

      Finder inRow(String id, String text) =>
          find.descendant(of: rowOf(id), matching: find.text(text));
      expect(inRow('theirs', 'Invitee theirs'), findsOneWidget);
      expect(inRow('theirs', 'Participant'), findsOneWidget);
      expect(inRow('theirs', 'Invited by user-bo'), findsOneWidget);
      expect(inRow('theirs', 'Expires Dec 11, 2026'), findsOneWidget);
      expect(inRow('old', 'Expired Dec 11, 2026'), findsOneWidget);
      expect(
        tester.getSemantics(inRow('theirs', 'Invitee theirs')),
        isSemantics(
          label:
              'Invitee theirs\nParticipant\nInvited by user-bo\n'
              'Expires Dec 11, 2026',
        ),
      );
      handle.dispose();
    });

    testWidgets('an empty list says there are none', (tester) async {
      await show(tester, _viewed());

      expect(inSection('No open invites.'), findsOneWidget);
    });

    testWidgets('the host own invite offers Withdraw, another person invite '
        'offers Revoke', (tester) async {
      final handle = tester.ensureSemantics();
      server.listing(both());
      await show(tester, _viewed());

      expect(withdrawOf('mine'), findsOneWidget);
      expect(revokeOf('mine'), findsNothing);
      expect(revokeOf('theirs'), findsOneWidget);
      expect(withdrawOf('theirs'), findsNothing);
      // Each names whose invite it is, for a screen reader moving by
      // control.
      expect(
        tester.getSemantics(withdrawOf('mine')),
        isSemantics(
          label: 'Withdraw your invite to Invitee mine',
          isButton: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(revokeOf('theirs')),
        isSemantics(
          label: 'Revoke the invite to Invitee theirs',
          isButton: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('an expired invite offers neither, and nor does any row '
        'while the viewer is unknown', (tester) async {
      server.listing([
        eventInviteRow(
          'old-mine',
          inviterId: 'user-me',
          status: HouseholdInviteStatus.expired,
        ),
        eventInviteRow(
          'old-theirs',
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.expired,
        ),
      ]);
      await show(tester, _viewed());

      expect(rowOf('old-mine'), findsOneWidget);
      expect(rowOf('old-theirs'), findsOneWidget);
      expect(find.text('Revoke'), findsNothing);
      expect(find.text('Withdraw'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);

      // A household admin who doesn't attend, on a route built before the
      // session named its user: whose invite a row is can't be told.
      server.listing(both());
      await show(
        tester,
        _viewed(role: null, householdId: 'h-1'),
        viewerUserId: null,
        householdRole: (_) async => HouseholdRole.householdAdmin,
      );

      expect(rowOf('mine'), findsOneWidget);
      expect(rowOf('theirs'), findsOneWidget);
      expect(find.text('Revoke'), findsNothing);
      expect(find.text('Withdraw'), findsNothing);
    });

    testWidgets('a viewer the shell names only once the screen is up gives '
        'each row its action with the next thing the event shows', (
      tester,
    ) async {
      // A route built while the session was still being set up asks who
      // its user is and hears nobody. An admin of the event's household
      // who doesn't attend has no row on the event to name them either.
      String? viewer;
      server.listing(both());
      final detail = _viewed(role: null, householdId: 'h-1');
      await show(
        tester,
        detail,
        viewer: () => viewer,
        householdRole: (_) async => HouseholdRole.householdAdmin,
      );
      expect(rowOf('mine'), findsOneWidget);
      expect(find.text('Revoke'), findsNothing);
      expect(find.text('Withdraw'), findsNothing);

      // The session names its user, and nothing tells the screen. The next
      // thing the event shows asks again.
      viewer = 'user-me';
      await settle(tester);
      expect(find.text('Withdraw'), findsNothing);
      cache.add(
        EventDetail(
          snapshot: detail.snapshot.copyWith(
            event: detail.snapshot.event.copyWith(title: 'Catan evening'),
          ),
          attendance: detail.attendance,
        ),
      );
      await settle(tester);
      await settle(tester);

      expect(withdrawOf('mine'), findsOneWidget);
      expect(revokeOf('mine'), findsNothing);
      expect(revokeOf('theirs'), findsOneWidget);
    });

    testWidgets("the viewer's own row names them where the shell names "
        'nobody', (tester) async {
      server.listing(both());
      await show(tester, _viewed(), viewerUserId: null);

      expect(withdrawOf('mine'), findsOneWidget);
      expect(revokeOf('theirs'), findsOneWidget);
    });

    testWidgets('a household role that arrives late brings the list', (
      tester,
    ) async {
      final role = Completer<HouseholdRole?>();
      server.listing(both());
      await show(
        tester,
        _viewed(role: null, householdId: 'h-1'),
        householdRole: (_) => role.future,
        onInvite: (_, _) async => null,
      );

      // Nobody yet: no Invite, no list, and no request.
      expect(invite(), findsNothing);
      expect(section(), findsNothing);
      expect(server.calls, isEmpty);

      role.complete(HouseholdRole.householdOwner);
      await settle(tester);
      await settle(tester);

      expect(invite(), findsOneWidget);
      expect(section(), findsOneWidget);
      expect(server.reads, hasLength(1));
      expect(revokeOf('theirs'), findsOneWidget);
    });

    testWidgets('Revoke asks first, naming the person, and sends once '
        'confirmed', (tester) async {
      server
        ..listing(both())
        ..onRevoke = (id) async => eventInviteRow(
          id,
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.revoked,
        );
      await show(tester, _viewed());

      await press(tester, revokeOf('theirs'));
      expect(find.text('Revoke the invite to Invitee theirs?'), findsOneWidget);
      expect(find.text("They won't be able to accept it."), findsOneWidget);
      await tester.tap(find.text('Keep the invite'));
      await animate(tester);
      expect(server.writes, isEmpty);
      expect(outcome(), findsNothing);

      await press(tester, revokeOf('theirs'));
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);

      expect(server.writes, ['revoke(e-1, theirs)']);
      expect(inOutcome('Invite revoked.'), findsOneWidget);
      expect(liveRegionSaying('Invite revoked.'), findsOne);
      expect(toneOf(tester), BgeBannerTone.success);
      expect(rowOf('theirs'), findsNothing);
      expect(rowOf('mine'), findsOneWidget);
    });

    testWidgets('Withdraw asks first, naming the person, and sends once '
        'confirmed', (tester) async {
      server
        ..listing(both())
        ..onWithdraw = (id) async => eventInviteRow(
          id,
          inviterId: 'user-me',
          status: HouseholdInviteStatus.withdrawn,
        );
      await show(tester, _viewed());

      await press(tester, withdrawOf('mine'));
      expect(
        find.text('Withdraw your invite to Invitee mine?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep the invite'));
      await animate(tester);
      expect(server.writes, isEmpty);

      await press(tester, withdrawOf('mine'));
      await tester.tap(find.byKey(EventDetailScreen.inviteWithdrawConfirmKey));
      await animate(tester);

      expect(server.writes, ['withdraw(mine)']);
      expect(inOutcome('Invite withdrawn.'), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.success);
      expect(rowOf('mine'), findsNothing);
      expect(rowOf('theirs'), findsOneWidget);
    });

    testWidgets('a row with no name is asked about as this person', (
      tester,
    ) async {
      server.listing([
        eventInviteRow(
          'theirs',
          inviterId: 'user-bo',
        ).copyWith(inviteeName: null),
      ]);
      await show(tester, _viewed());

      expect(
        find.descendant(
          of: rowOf('theirs'),
          matching: find.text('This person'),
        ),
        findsOneWidget,
      );
      await press(tester, revokeOf('theirs'));
      expect(find.text('Revoke the invite to this person?'), findsOneWidget);
    });

    testWidgets('a row shows it is busy while its revoke is out, and its '
        'button waits', (tester) async {
      final revoked = Completer<PartyInvite>();
      server
        ..listing(both())
        ..onRevoke = (_) => revoked.future;
      await show(tester, _viewed());

      await press(tester, revokeOf('theirs'));
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);

      expect(
        find.descendant(
          of: rowOf('theirs'),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(revokeOf('theirs')).onPressed, isNull);
      // The other row's still answers.
      expect(
        tester.widget<TextButton>(withdrawOf('mine')).onPressed,
        isNotNull,
      );

      revoked.complete(
        eventInviteRow(
          'theirs',
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.revoked,
        ),
      );
      await animate(tester);
      expect(rowOf('theirs'), findsNothing);
    });

    testWidgets("a revoke's 409 says the invite was already answered or "
        'ended, and reads the list again', (tester) async {
      server
        ..listing(both())
        ..onRevoke = (_) async => throw inviteRefused(
          409,
          code: InviteRefusedException.inviteNotOutstanding,
        );
      await show(tester, _viewed());
      // They accepted meanwhile, so the next read leaves the row out.
      server.listing([eventInviteRow('mine', inviterId: 'user-me')]);

      await press(tester, revokeOf('theirs'));
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);

      expect(inOutcome(_alreadySettledCopy), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.warning);
      expect(server.reads, hasLength(2));
      expect(rowOf('theirs'), findsNothing);
    });

    testWidgets("a withdraw's 409 says the same", (tester) async {
      server
        ..listing(both())
        ..onWithdraw = (_) async => throw inviteRefused(409);
      await show(tester, _viewed());

      await press(tester, withdrawOf('mine'));
      await tester.tap(find.byKey(EventDetailScreen.inviteWithdrawConfirmKey));
      await animate(tester);

      expect(inOutcome(_alreadySettledCopy), findsOneWidget);
      expect(toneOf(tester), BgeBannerTone.warning);
    });

    testWidgets("a revoke's and a withdraw's 404 read the list again, not "
        'the event: the invite went, not the event', (tester) async {
      server
        ..listing(both())
        ..onRevoke = ((_) async => throw inviteRefused(404))
        ..onWithdraw = (_) async => throw inviteRefused(404);
      final remote = reading();
      await show(tester, _viewed(), remote: remote);
      final eventReads = remote.detailRequests.length;

      await press(tester, revokeOf('theirs'));
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);
      await press(tester, withdrawOf('mine'));
      await tester.tap(find.byKey(EventDetailScreen.inviteWithdrawConfirmKey));
      await animate(tester);

      expect(server.writes, hasLength(2));
      expect(server.reads, hasLength(3));
      expect(remote.detailRequests, hasLength(eventReads));
    });

    testWidgets('a refused revoke whose re-read fails leaves its banner over '
        'a list that says it could not load, with a retry', (tester) async {
      server
        ..listing(both())
        ..onRevoke = (_) async => throw inviteRefused(403);
      await show(tester, _viewed());
      // The viewer's role went: the list's own read is refused too.
      server.onFetch = (_, _, _) async => throw inviteRefused(403);

      await press(tester, revokeOf('theirs'));
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);

      // What the revoke ended in, in the header, and the list's own state
      // under its heading: neither says what the other does.
      expect(
        inOutcome("You can't revoke this invite any more."),
        findsOneWidget,
      );
      expect(toneOf(tester), BgeBannerTone.warning);
      expect(inSection(_listFailedCopy), findsOneWidget);
      expect(rowOf('theirs'), findsNothing);
      expect(rowOf('mine'), findsNothing);

      // The retry reads the list again, under the banner that stays.
      server.listing(both());
      await press(tester, find.byKey(EventDetailScreen.invitesRetryKey));

      expect(inSection(_listFailedCopy), findsNothing);
      expect(rowOf('theirs'), findsOneWidget);
      expect(
        inOutcome("You can't revoke this invite any more."),
        findsOneWidget,
      );
    });

    testWidgets('a co-host demoted elsewhere loses the section: the revoke '
        'and the list read refused with 403 read the event, which says so', (
      tester,
    ) async {
      // The read's answer brings the viewer's own row as the server has it,
      // as the app's cache does.
      when(
        () => repository.cacheEvent(any(), source: any(named: 'source')),
      ).thenAnswer((invocation) async {
        cached = EventDetail(
          snapshot: invocation.positionalArguments.first as EventSnapshot,
          attendance: served.attendance,
        );
        cache.add(cached);
        return true;
      });
      server
        ..listing(both())
        ..onRevoke = (_) async => throw inviteRefused(403);
      final remote = reading();
      await show(tester, _viewed(role: EventRole.coHost), remote: remote);
      expect(section(), findsOneWidget);
      final eventReads = remote.detailRequests.length;
      // Made a participant on another device: the server knows, the cache
      // doesn't yet.
      served = _viewed(role: EventRole.participant);
      server.onFetch = (_, _, _) async => throw inviteRefused(403);

      await tester.ensureVisible(revokeOf('theirs'));
      await tester.pump();
      focusOf(tester, revokeOf('theirs')).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);
      await animate(tester);

      expect(remote.detailRequests, hasLength(eventReads + 1));
      // No list to retry, since no retry could load it.
      expect(section(), findsNothing);
      // What the revoke ended in outlasts the section, and keeps the focus
      // its row's Revoke handed on.
      expect(
        inOutcome("You can't revoke this invite any more."),
        findsOneWidget,
      );
      expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);
    });

    for (final own in [false, true]) {
      final action = own ? 'Withdraw' : 'Revoke';
      testWidgets('a $action confirmed after a sync took the section away '
          'sends nothing, says so, and hands focus to Dismiss', (tester) async {
        server.listing(both());
        await show(tester, _viewed(role: EventRole.coHost));
        final row = own ? withdrawOf('mine') : revokeOf('theirs');

        await tester.ensureVisible(row);
        await tester.pump();
        focusOf(tester, row).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await animate(tester);
        // Made a participant on another device, while the dialog is open.
        cache.add(_viewed(role: EventRole.participant));
        await animate(tester);
        expect(section(), findsNothing);

        await tester.tap(
          find.byKey(
            own
                ? EventDetailScreen.inviteWithdrawConfirmKey
                : EventDetailScreen.inviteRevokeConfirmKey,
          ),
        );
        await animate(tester);

        expect(server.writes, isEmpty);
        const copy =
            "You can no longer see this event's invites. Nothing was sent.";
        expect(inOutcome(copy), findsOneWidget);
        expect(liveRegionSaying(copy), findsOne);
        expect(toneOf(tester), BgeBannerTone.warning);
        expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);
      });

      testWidgets('a $action confirmed after a read left its row out, the '
          'section staying, sends nothing, says so, and hands focus to '
          'Dismiss', (tester) async {
        // The other row's write is out while this row's dialog is open, and
        // its 409 reads the list again, which leaves this row out.
        final held = Completer<PartyInvite>();
        Future<PartyInvite> settled(String _) => held.future;
        server
          ..listing(both())
          ..onRevoke = settled
          ..onWithdraw = settled;
        await show(tester, _viewed(role: EventRole.coHost));
        final row = own ? withdrawOf('mine') : revokeOf('theirs');
        final other = own ? revokeOf('theirs') : withdrawOf('mine');

        await press(tester, other);
        await tester.tap(
          find.byKey(
            own
                ? EventDetailScreen.inviteRevokeConfirmKey
                : EventDetailScreen.inviteWithdrawConfirmKey,
          ),
        );
        await animate(tester);
        await press(tester, row);
        server.listing([
          if (own)
            eventInviteRow('theirs', inviterId: 'user-bo')
          else
            eventInviteRow('mine', inviterId: 'user-me'),
        ]);
        held.completeError(
          inviteRefused(409, code: InviteRefusedException.inviteNotOutstanding),
        );
        await animate(tester);
        expect(section(), findsOneWidget);
        expect(row, findsNothing);

        await tester.tap(
          find.byKey(
            own
                ? EventDetailScreen.inviteWithdrawConfirmKey
                : EventDetailScreen.inviteRevokeConfirmKey,
          ),
        );
        await animate(tester);

        expect(server.writes, hasLength(1));
        const copy = 'That invite is no longer on the list. Nothing was sent.';
        expect(inOutcome(copy), findsOneWidget);
        expect(liveRegionSaying(copy), findsOne);
        expect(toneOf(tester), BgeBannerTone.warning);
        expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);
      });
    }

    testWidgets('a list read refused with 403 reads the event once; where the '
        'event still lets the viewer list, the retry stays', (tester) async {
      server.onFetch = (_, _, _) async => throw inviteRefused(403);
      final remote = reading();
      await show(tester, _viewed(), remote: remote);
      await animate(tester);

      // The open's read, and the one the refusal asked for.
      expect(remote.detailRequests, hasLength(2));
      expect(inSection(_listFailedCopy), findsOneWidget);
      // The event's answer is the same, so the list isn't read again.
      expect(server.reads, hasLength(1));

      // Each retry the server refuses asks the event once more.
      await press(tester, find.byKey(EventDetailScreen.invitesRetryKey));
      await animate(tester);

      expect(server.reads, hasLength(2));
      expect(remote.detailRequests, hasLength(3));
      expect(inSection(_listFailedCopy), findsOneWidget);
    });

    testWidgets('a list read that fails offline reads no event', (
      tester,
    ) async {
      server.onFetch = (_, _, _) async => throw inviteOffline();
      final remote = reading();
      await show(tester, _viewed(), remote: remote);
      await animate(tester);

      expect(remote.detailRequests, hasLength(1));
      expect(inSection(_listFailedCopy), findsOneWidget);
    });

    testWidgets('a second revoke confirmed for a row already answered sends '
        'nothing more', (tester) async {
      final first = Completer<PartyInvite>();
      server
        ..listing([
          eventInviteRow('a', inviterId: 'user-bo'),
          eventInviteRow('b', inviterId: 'user-bo'),
        ])
        ..onRevoke = (id) => id == 'a'
            ? first.future
            : Future.value(
                eventInviteRow(
                  id,
                  inviterId: 'user-bo',
                  status: HouseholdInviteStatus.revoked,
                ),
              );
      await show(tester, _viewed());

      Future<void> revoke(String id) async {
        await press(tester, revokeOf(id));
        await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
        await animate(tester);
      }

      // The first is out. The second waits its turn behind it, and its row
      // is asked about twice meanwhile.
      await revoke('a');
      await revoke('b');
      await revoke('b');
      expect(server.writes, ['revoke(e-1, a)']);

      first.complete(
        eventInviteRow(
          'a',
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.revoked,
        ),
      );
      await animate(tester);

      // One revoke each: the second ask finds its row gone.
      expect(server.writes, ['revoke(e-1, a)', 'revoke(e-1, b)']);
      expect(rowOf('a'), findsNothing);
      expect(rowOf('b'), findsNothing);
      expect(inOutcome('Invite revoked.'), findsOneWidget);
    });

    testWidgets('More reads the next page, under the rows', (tester) async {
      final asked = <int>[];
      server.onFetch = (_, page, limit) async {
        asked.add(page);
        return page == 1
            ? invitePageOf(firstPage(), limit: limit, hasMore: true)
            : invitePageOf(
                [eventInviteRow('b', inviterId: 'user-bo')],
                page: page,
                limit: limit,
              );
      };
      await show(tester, _viewed());
      final more = find.byKey(EventDetailScreen.invitesMoreKey);
      expect(rowOf('a0'), findsOneWidget);
      expect(rowOf('b'), findsNothing);
      expect(more, findsOneWidget);

      await press(tester, more);

      expect(asked, [1, 2]);
      expect(rowOf('a0'), findsOneWidget);
      expect(rowOf('b'), findsOneWidget);
      expect(more, findsNothing);
      // Under the rows it was read after.
      expect(
        tester.getTopLeft(rowOf('b')).dy,
        greaterThan(tester.getTopLeft(rowOf('a24')).dy),
      );
    });

    testWidgets('offline, Invite and each row action are disabled and say '
        'why', (tester) async {
      final offline = ValueNotifier(false);
      addTearDown(offline.dispose);
      server.listing(both());
      await show(
        tester,
        _viewed(),
        onInvite: (_, _) async => null,
        offline: offline,
      );
      expect(tester.widget<TextButton>(invite()).onPressed, isNotNull);
      expect(inSection(_onlineOnlyCopy), findsNothing);

      offline.value = true;
      await settle(tester);

      expect(tester.widget<TextButton>(invite()).onPressed, isNull);
      expect(tester.widget<TextButton>(revokeOf('theirs')).onPressed, isNull);
      expect(tester.widget<TextButton>(withdrawOf('mine')).onPressed, isNull);
      // Once under each row's action.
      expect(inSection(_onlineOnlyCopy), findsNWidgets(2));
    });

    testWidgets('focus on a row action goes to Dismiss when its row leaves, '
        'and from Dismiss to the page heading', (tester) async {
      server
        ..listing(both())
        ..onRevoke = (id) async => eventInviteRow(
          id,
          inviterId: 'user-bo',
          status: HouseholdInviteStatus.revoked,
        );
      await show(tester, _viewed());

      // From the keyboard: the dialog hands the focus back to Revoke as it
      // closes, and the row then leaves under it.
      await tester.ensureVisible(revokeOf('theirs'));
      await tester.pump();
      focusOf(tester, revokeOf('theirs')).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);
      await animate(tester);

      expect(rowOf('theirs'), findsNothing);
      // Not to the next row's Withdraw, which another Enter would press.
      expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);

      expect(outcome(), findsNothing);
      // On the page's heading, which is no Tab stop: the next Tab goes on
      // from the top of the page.
      final heading = FocusManager.instance.primaryFocus!;
      expect(heading.skipTraversal, isTrue);
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is Focus && widget.focusNode == heading,
          ),
          matching: find.text('Events'),
        ),
        findsOneWidget,
      );
    });

    /// Refuses a revoke of Bo's row, pressed from the keyboard, and holds
    /// the list's read that follows on [reread]. Ends with the refusal's
    /// banner showing, focus back on Revoke, and that read still out.
    Future<void> refuseRevoke(
      WidgetTester tester,
      Completer<PaginatedResult<PartyInvite>> reread, {
      required InviteRefusedException error,
    }) async {
      server
        ..listing(both())
        ..onRevoke = (_) async => throw error;
      await show(tester, _viewed());
      server.onFetch = (_, _, _) => reread.future;

      await tester.ensureVisible(revokeOf('theirs'));
      await tester.pump();
      focusOf(tester, revokeOf('theirs')).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);
      await tester.tap(find.byKey(EventDetailScreen.inviteRevokeConfirmKey));
      await animate(tester);
      await animate(tester);

      expect(outcome(), findsOneWidget);
      expect(server.reads, hasLength(2));
      // The row is still there, so its Revoke keeps the focus.
      expect(focusOf(tester, revokeOf('theirs')).hasPrimaryFocus, isTrue);
    }

    final rereads =
        <
          ({
            String name,
            InviteRefusedException error,
            void Function(Completer<PaginatedResult<PartyInvite>> reread) end,
          })
        >[
          (
            name: 'takes its row away',
            error: inviteRefused(
              409,
              code: InviteRefusedException.inviteNotOutstanding,
            ),
            end: (reread) => reread.complete(
              invitePageOf([eventInviteRow('mine', inviterId: 'user-me')]),
            ),
          ),
          (
            name: 'finds its row expired, with no action',
            error: inviteRefused(410),
            end: (reread) => reread.complete(
              invitePageOf([
                eventInviteRow('mine', inviterId: 'user-me'),
                eventInviteRow(
                  'theirs',
                  inviterId: 'user-bo',
                  status: HouseholdInviteStatus.expired,
                ),
              ]),
            ),
          ),
          (
            name: 'fails',
            error: inviteRefused(403),
            end: (reread) => reread.completeError(inviteRefused(403)),
          ),
        ];

    for (final reread in rereads) {
      testWidgets('focus on Revoke goes to Dismiss when the re-read after '
          'its refusal ${reread.name}', (tester) async {
        final held = Completer<PaginatedResult<PartyInvite>>();
        await refuseRevoke(tester, held, error: reread.error);

        reread.end(held);
        await animate(tester);
        await animate(tester);

        expect(revokeOf('theirs'), findsNothing);
        expect(outcome(), findsOneWidget);
        // Not to the route's scope, from which Tab starts at the top.
        expect(focusOf(tester, dismiss()).hasPrimaryFocus, isTrue);
      });
    }

    testWidgets('a user who moves on before the re-read after a refusal '
        'keeps their place as it takes the row away', (tester) async {
      final held = Completer<PaginatedResult<PartyInvite>>();
      await refuseRevoke(
        tester,
        held,
        error: inviteRefused(
          409,
          code: InviteRefusedException.inviteNotOutstanding,
        ),
      );
      // On to their own row's Withdraw, which the read leaves.
      final withdraw = focusOf(tester, withdrawOf('mine'))..requestFocus();
      await tester.pump();

      held.complete(
        invitePageOf([eventInviteRow('mine', inviterId: 'user-me')]),
      );
      await animate(tester);
      await animate(tester);

      expect(rowOf('theirs'), findsNothing);
      expect(withdraw.hasPrimaryFocus, isTrue);
    });

    testWidgets('the retry keeps its place and its focus while its read '
        'runs, and through a second failure', (tester) async {
      final handle = tester.ensureSemantics();
      server.onFetch = (_, _, _) async => throw inviteOffline();
      await show(tester, _viewed());
      final retry = find.byKey(EventDetailScreen.invitesRetryKey);
      expect(inSection(_listFailedCopy), findsOneWidget);

      final read = Completer<PaginatedResult<PartyInvite>>();
      server.onFetch = (_, _, _) => read.future;
      await tester.ensureVisible(retry);
      await tester.pump();
      final focus = focusOf(tester, retry)..requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);

      // Still there, saying the read is under way: a spinner in the rows'
      // place would have taken the button, and the focus with it (#607).
      expect(server.reads, hasLength(2));
      expect(inSection(_listFailedCopy), findsOneWidget);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(
        tester.getSemantics(retry),
        isSemantics(label: 'Refreshing…', isEnabled: false, isFocused: true),
      );
      // A press meanwhile reads nothing more.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(server.reads, hasLength(2));

      read.completeError(inviteOffline());
      await settle(tester);
      expect(inSection(_listFailedCopy), findsOneWidget);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(
        tester.getSemantics(retry),
        isSemantics(label: 'Try again', isEnabled: true, isFocused: true),
      );
      handle.dispose();
    });

    testWidgets('focus on the retry goes to the section heading once the '
        'rows are in', (tester) async {
      server.onFetch = (_, _, _) async => throw inviteOffline();
      await show(tester, _viewed());
      final retry = find.byKey(EventDetailScreen.invitesRetryKey);
      // Something the page focused before, which a lost focus falls back to.
      await tester.ensureVisible(
        find.byKey(EventDetailScreen.attendeeMenuKey('att-2')),
      );
      await tester.pump();
      focusOf(
        tester,
        find.byKey(EventDetailScreen.attendeeMenuKey('att-2')),
      ).requestFocus();
      await tester.pump();

      server.listing(both());
      await tester.ensureVisible(retry);
      await tester.pump();
      focusOf(tester, retry).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await animate(tester);

      // The warning went with the failure, and its button with it. Focus is
      // on the section's heading, which Tab skips, not back on Ada's menu,
      // which another Enter would open.
      expect(retry, findsNothing);
      expect(rowOf('mine'), findsOneWidget);
      final heading = FocusManager.instance.primaryFocus!;
      expect(heading.skipTraversal, isTrue);
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is Focus && widget.focusNode == heading,
          ),
          matching: find.text('Invites'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('focus on Load more goes to the section heading once the '
        'last page is in', (tester) async {
      final next = Completer<PaginatedResult<PartyInvite>>();
      server.onFetch = (_, page, limit) => page == 1
          ? Future.value(
              invitePageOf(firstPage(), limit: limit, hasMore: true),
            )
          : next.future;
      await show(tester, _viewed());
      final more = find.byKey(EventDetailScreen.invitesMoreKey);

      await tester.ensureVisible(more);
      await tester.pump();
      focusOf(tester, more).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);

      // Reading: the button waits where it is, and the place is kept.
      expect(tester.widget<OutlinedButton>(more).onPressed, isNull);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'BgeFocusPark');

      next.complete(
        invitePageOf([eventInviteRow('b', inviterId: 'user-bo')], page: 2),
      );
      await animate(tester);

      expect(more, findsNothing);
      expect(rowOf('b'), findsOneWidget);
      final heading = FocusManager.instance.primaryFocus!;
      expect(heading.skipTraversal, isTrue);
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is Focus && widget.focusNode == heading,
          ),
          matching: find.text('Invites'),
        ),
        findsOneWidget,
      );
    });
  });

  group('accessibility audit', () {
    /// Mine, which the viewer sent, Bo's, and one that ran out.
    List<PartyInvite> rows() => [
      eventInviteRow('mine', inviterId: 'user-me'),
      eventInviteRow('theirs', inviterId: 'user-bo'),
      eventInviteRow(
        'old',
        inviterId: 'user-bo',
        status: HouseholdInviteStatus.expired,
      ),
    ];

    /// The host alone on the roster, so the page fits `useWholePage`'s view
    /// with the invites under it at 320dp × 2.0.
    final host = EventDetail(
      snapshot: _viewed().snapshot.copyWith(attendees: [_me(EventRole.host)]),
      attendance: _me(EventRole.host),
    );

    late ValueNotifier<bool> offline;

    setUp(() {
      offline = ValueNotifier(true);
      addTearDown(offline.dispose);
    });

    /// The screen as the app opens it for a host: both invite clients, the
    /// viewer and a way to the invite page.
    Widget Function(ThemeData) screen({bool isOffline = false}) =>
        (theme) => harness(
          theme: theme,
          onInvite: (_, _) async => null,
          offline: isOffline ? offline : null,
        );

    /// Shows [host], and lets the reads it starts end.
    Future<void> showing(WidgetTester tester) async {
      cached = host;
      served = host;
      cache.add(host);
      await settle(tester);
      await settle(tester);
      expect(find.text('Catan night'), findsOneWidget);
    }

    // The list's first read still out: the spinner never settles.
    auditScreen(
      'EventDetailScreen invites loading, whole page',
      build: screen(),
      settle: false,
      arrange: (tester) async {
        final read = Completer<PaginatedResult<PartyInvite>>();
        addTearDown(() => read.complete(invitePageOf(const [])));
        server.onFetch = (_, _, _) => read.future;
        await showing(tester);
        tester.view.physicalSize =
            Size(
              tester.view.physicalSize.width / tester.view.devicePixelRatio,
              6000,
            ) *
            tester.view.devicePixelRatio;
        await tester.pump();
        expect(invite(), findsOneWidget);
        expect(section(), findsOneWidget);
        expect(
          find.descendant(
            of: section(),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
      },
    );

    // A row with Withdraw, one with Revoke, and an expired one with neither.
    auditScreen(
      'EventDetailScreen invites ready with rows, whole page',
      build: screen(),
      arrange: (tester) async {
        server.listing(rows());
        await showing(tester);
        await useWholePage(tester);
        expect(invite(), findsOneWidget);
        expect(withdrawOf('mine'), findsOneWidget);
        expect(revokeOf('theirs'), findsOneWidget);
        expect(rowOf('old'), findsOneWidget);
        expectWholePage(tester);
      },
    );

    auditScreen(
      'EventDetailScreen invites failed, whole page',
      build: screen(),
      arrange: (tester) async {
        server.onFetch = (_, _, _) async => throw inviteOffline();
        await showing(tester);
        await useWholePage(tester);
        expect(inSection(_listFailedCopy), findsOneWidget);
        expect(find.byKey(EventDetailScreen.invitesRetryKey), findsOneWidget);
        expectWholePage(tester);
      },
    );

    // Revoke's dialog, which names the person.
    auditScreen(
      'EventDetailScreen revoke dialog',
      build: screen(),
      arrange: (tester) async {
        server.listing(rows());
        await showing(tester);
        await tester.ensureVisible(revokeOf('theirs'));
        await tester.pumpAndSettle();
        await tester.tap(revokeOf('theirs'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(EventDetailScreen.inviteRevokeConfirmKey),
          findsOneWidget,
        );
      },
    );

    // Withdraw's, for the viewer's own.
    auditScreen(
      'EventDetailScreen withdraw dialog',
      build: screen(),
      arrange: (tester) async {
        server.listing(rows());
        await showing(tester);
        await tester.ensureVisible(withdrawOf('mine'));
        await tester.pumpAndSettle();
        await tester.tap(withdrawOf('mine'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(EventDetailScreen.inviteWithdrawConfirmKey),
          findsOneWidget,
        );
      },
    );

    // Invite and each row's action are disabled and say why.
    auditScreen(
      'EventDetailScreen invites offline, whole page',
      build: screen(isOffline: true),
      arrange: (tester) async {
        server.listing(rows());
        await showing(tester);
        await useWholePage(tester);
        expect(tester.widget<TextButton>(invite()).onPressed, isNull);
        expect(
          tester.widget<TextButton>(withdrawOf('mine')).onPressed,
          isNull,
        );
        expect(
          tester.widget<TextButton>(revokeOf('theirs')).onPressed,
          isNull,
        );
        expect(inSection(_onlineOnlyCopy), findsNWidgets(2));
        expectWholePage(tester);
      },
    );

    // How a send went, over the page, with the list under it.
    auditScreen(
      'EventDetailScreen invite outcome banner',
      pump: (tester, theme) => tester.pumpWidget(
        harness(theme: theme, onInvite: (_, _) async => _cy()),
      ),
      arrange: (tester) async {
        server
          ..listing(rows())
          ..onSend = (_, _) async => throw inviteRefused(409);
        await showing(tester);
        await tester.ensureVisible(invite());
        await tester.pumpAndSettle();
        await tester.tap(invite());
        await tester.pumpAndSettle();
        expect(
          inOutcome("They're already coming, or already invited."),
          findsOneWidget,
        );
      },
    );
  });
}
