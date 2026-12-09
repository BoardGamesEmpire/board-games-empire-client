import 'package:bge_test_support/widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/repositories.dart';
import 'package:language_picker/language_picker.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/fake_language_remote.dart';

typedef _Submitted = ({
  String name,
  String? description,
  MemberInvitePolicy? memberInvitePolicy,
  Reach? reach,
  LanguageTagRef? language,
  Reach? gamePoolReach,
});

class _MockHouseholdRepository extends Mock implements HouseholdRepository {}

/// Answers every update with the household it was built with, and records
/// what it was sent.
class _RecordingHouseholdRemote implements HouseholdRemoteDataSource {
  _RecordingHouseholdRemote(this._answer);

  final Household _answer;
  final List<HouseholdUpdate> updates = [];

  @override
  Future<Household> updateHousehold(
    String householdId,
    HouseholdUpdate update,
  ) async {
    updates.add(update);
    return _answer;
  }

  @override
  Future<List<GamePoolGame>> fetchGamePool(
    String householdId, {
    Future<void>? cancelled,
  }) => throw UnimplementedError('fetchGamePool was not expected');

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _portuguese = LanguageTagRef(
  id: 'lt_pt',
  tag: 'pt-BR',
  name: 'Portuguese (Brazil)',
);

const _french = LanguageTagRef(id: 'lt_fr', tag: 'fr', name: 'French');

/// A household this app has read whole: Members only, with a Members only
/// game pool and no language, unless a test says otherwise.
Household _household({
  String name = 'Den',
  String? description = 'Board games',
  MemberInvitePolicy? policy = MemberInvitePolicy.needsApproval,
  Reach reach = Reach.private,
  String? languageTagId,
  LanguageTagRef? language,
  Reach gamePoolReach = Reach.private,
}) => Household(
  id: 'hh_1',
  name: name,
  description: description,
  reach: reach,
  languageTagId: languageTagId ?? language?.id,
  language: language,
  settings: policy == null
      ? null
      : HouseholdSettings(
          memberInvitePolicy: policy,
          gamePoolReach: gamePoolReach,
        ),
  createdAt: DateTime.utc(2026, 10),
  updatedAt: DateTime.utc(2026, 10),
);

const _onlineOnlyCopy = "Available when you're online";
const _noRemoveCopy = 'A language can be changed but not removed yet.';
const _cappedCopy = "It can't reach further than who can see the household.";
const _narrowedCopy = 'The game pool narrows to match.';
const _notLoadedCopy = 'Set, but not loaded on this device yet';
const _unreadCopy = 'Not loaded on this device yet';

void main() {
  late List<_Submitted> submitted;
  late FakeLanguageRemote languages;

  setUpAll(() => registerFallbackValue(_household()));

  setUp(() {
    submitted = [];
    languages = FakeLanguageRemote();
  });

  Widget wrap(Widget child, {ValueListenable<bool>? offline}) => MaterialApp(
    theme: BgeTheme.light(),
    localizationsDelegates: const [
      ...HouseholdLocalizations.localizationsDelegates,
      LanguagePickerLocalizations.delegate,
    ],
    supportedLocales: HouseholdLocalizations.supportedLocales,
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
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  Widget form(
    Household initial, {
    bool submitting = false,
    ValueListenable<bool>? offline,
  }) => wrap(
    offline: offline,
    EditHouseholdForm(
      initial: initial,
      languages: languages,
      submitting: submitting,
      onSubmit:
          ({
            required name,
            description,
            memberInvitePolicy,
            reach,
            language,
            gamePoolReach,
          }) => submitted.add((
            name: name,
            description: description,
            memberInvitePolicy: memberInvitePolicy,
            reach: reach,
            language: language,
            gamePoolReach: gamePoolReach,
          )),
    ),
  );

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.tap(find.byKey(EditHouseholdForm.submitButtonKey));
    await tester.pump();
  }

  /// What saving the last submit sends for [original], or null when it
  /// sends nothing: the form hands over what it holds, and the bloc sends
  /// only what changed from the household the form opened with.
  ///
  /// The bloc runs off the test's fake clock, where its close never ends.
  Future<HouseholdUpdate?> sentFor(
    WidgetTester tester,
    Household original,
  ) async {
    final values = submitted.last;
    final remote = _RecordingHouseholdRemote(original);
    final state = await tester.runAsync(() async {
      final repository = _MockHouseholdRepository();
      when(() => repository.cacheHousehold(any())).thenAnswer((_) async {});
      final bloc = EditHouseholdBloc(
        original: original,
        remote: remote,
        repository: repository,
      );
      final landed = bloc.stream
          .firstWhere(
            (state) =>
                state is EditHouseholdSaved || state is EditHouseholdFailed,
          )
          .timeout(const Duration(seconds: 5));
      bloc.add(
        EditHouseholdSubmitted(
          name: values.name,
          description: values.description,
          memberInvitePolicy: values.memberInvitePolicy,
          reach: values.reach,
          language: values.language,
          gamePoolReach: values.gamePoolReach,
        ),
      );
      final state = await landed;
      await bloc.close();
      return state;
    });
    expect(state, isA<EditHouseholdSaved>());
    return remote.updates.singleOrNull;
  }

  String fieldText(WidgetTester tester, Key key) => tester
      .widget<EditableText>(
        find.descendant(
          of: find.byKey(key),
          matching: find.byType(EditableText),
        ),
      )
      .controller
      .text;

  RadioGroup<MemberInvitePolicy?> radioGroup(WidgetTester tester) =>
      tester.widget(find.byType(RadioGroup<MemberInvitePolicy?>));

  Future<void> tapOption(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await tester.tap(find.byKey(key));
    await tester.pump();
  }

  Finder reachOption(Reach reach) =>
      find.byKey(EditHouseholdForm.reachOptionKey(reach));
  Finder gamePoolOption(Reach reach) =>
      find.byKey(EditHouseholdForm.gamePoolReachOptionKey(reach));
  final reachUnchanged = find.byKey(EditHouseholdForm.reachUnchangedKey);
  final gamePoolUnchanged = find.byKey(
    EditHouseholdForm.gamePoolReachUnchangedKey,
  );
  final languageButton = find.byKey(EditHouseholdForm.languageButtonKey);

  /// The group [option] is in.
  RadioGroup<Reach?> groupOf(WidgetTester tester, Finder option) =>
      tester.widget(
        find.ancestor(of: option, matching: find.byType(RadioGroup<Reach?>)),
      );

  /// Who can see it, as the form holds it.
  Reach? reachChosen(WidgetTester tester) =>
      groupOf(tester, reachOption(Reach.private)).groupValue;

  /// Who can open the game pool, as the form holds it.
  Reach? gamePoolChosen(WidgetTester tester) =>
      groupOf(tester, gamePoolOption(Reach.private)).groupValue;

  RadioListTile<Reach?> tile(WidgetTester tester, Finder option) =>
      tester.widget<RadioListTile<Reach?>>(option);

  /// The keys of the options in [option]'s group, top to bottom.
  List<Key?> listedWith(WidgetTester tester, Finder option) {
    final tiles =
        find
            .descendant(
              of: find.ancestor(
                of: option,
                matching: find.byType(RadioGroup<Reach?>),
              ),
              matching: find.byType(RadioListTile<Reach?>),
            )
            .evaluate()
            .toList()
          ..sort(
            (a, b) => tester
                .getTopLeft(find.byWidget(a.widget))
                .dy
                .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
          );
    return [for (final e in tiles) e.widget.key];
  }

  Future<void> tapOn(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  /// A page that lists [tags] and answers every read with it.
  void listing(List<LanguageTagRef> tags) =>
      languages.onFetchLanguageTags = (_, _, _) async => tagPageOf(tags);

  /// Presses Choose a language and lets the picker open and read.
  Future<void> openPicker(WidgetTester tester) async {
    await tester.ensureVisible(languageButton);
    await tester.tap(languageButton);
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, LanguageTagRef tag) async {
    await tester.tap(find.byKey(LanguageTagPickerDialog.rowKey(tag.id)));
    await tester.pumpAndSettle();
  }

  group('EditHouseholdForm', () {
    testWidgets("starts from the household's values", (tester) async {
      await tester.pumpWidget(form(_household()));

      expect(fieldText(tester, EditHouseholdForm.nameFieldKey), 'Den');
      expect(
        fieldText(tester, EditHouseholdForm.descriptionFieldKey),
        'Board games',
      );
      expect(find.text('Household name'), findsOneWidget);
      expect(find.text('Description (optional)'), findsOneWidget);
      expect(find.text('Who can invite'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Save changes'), findsOneWidget);
    });

    testWidgets('submitting unchanged hands back the values it opened '
        'with', (tester) async {
      await tester.pumpWidget(form(_household()));

      await submit(tester);

      expect(submitted, [
        (
          name: 'Den',
          description: 'Board games',
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.private,
          language: null,
          gamePoolReach: Reach.private,
        ),
      ]);
    });

    testWidgets('a whitespace-only name is refused inline', (tester) async {
      await tester.pumpWidget(form(_household()));

      await tester.enterText(find.byKey(EditHouseholdForm.nameFieldKey), '   ');
      await submit(tester);

      expect(find.text('Enter a name for your household.'), findsOneWidget);
      expect(submitted, isEmpty);
    });

    testWidgets('submits trimmed values and a null for a blank '
        'description', (tester) async {
      await tester.pumpWidget(form(_household()));

      await tester.enterText(
        find.byKey(EditHouseholdForm.nameFieldKey),
        '  Annex  ',
      );
      await tester.enterText(
        find.byKey(EditHouseholdForm.descriptionFieldKey),
        '   ',
      );
      await submit(tester);

      expect(submitted, [
        (
          name: 'Annex',
          description: null,
          memberInvitePolicy: MemberInvitePolicy.needsApproval,
          reach: Reach.private,
          language: null,
          gamePoolReach: Reach.private,
        ),
      ]);
    });

    testWidgets('no policy is preselected when the cache has none', (
      tester,
    ) async {
      await tester.pumpWidget(form(_household(policy: null)));

      expect(radioGroup(tester).groupValue, isNull);
      expect(
        find.text(
          "This app doesn't know the current setting. Leave it as it is, or "
          'choose one to change it.',
        ),
        findsOneWidget,
      );

      await submit(tester);
      expect(submitted.single.memberInvitePolicy, isNull);
    });

    testWidgets('no policy is preselected when the cached one is '
        'unknown', (tester) async {
      await tester.pumpWidget(
        form(_household(policy: MemberInvitePolicy.unknown)),
      );

      expect(radioGroup(tester).groupValue, isNull);
      expect(
        find.textContaining("This app doesn't know the current setting."),
        findsOneWidget,
      );
    });

    testWidgets('leaving an unknown policy as it is can be chosen again '
        'after picking one', (tester) async {
      await tester.pumpWidget(form(_household(policy: null)));

      // With no settings read, the game pool offers the same option.
      expect(
        find.descendant(
          of: find.byKey(EditHouseholdForm.policyUnchangedKey),
          matching: find.text('Leave it as it is'),
        ),
        findsOneWidget,
      );

      await tapOption(
        tester,
        EditHouseholdForm.policyOptionKey(MemberInvitePolicy.direct),
      );
      expect(radioGroup(tester).groupValue, MemberInvitePolicy.direct);

      await tapOption(tester, EditHouseholdForm.policyUnchangedKey);
      expect(radioGroup(tester).groupValue, isNull);

      await submit(tester);
      expect(submitted.single.memberInvitePolicy, isNull);
    });

    testWidgets('a known policy offers no option to leave it as it is', (
      tester,
    ) async {
      await tester.pumpWidget(form(_household(policy: MemberInvitePolicy.off)));

      expect(find.byKey(EditHouseholdForm.policyUnchangedKey), findsNothing);
    });

    testWidgets('the cached policy is preselected', (tester) async {
      await tester.pumpWidget(form(_household(policy: MemberInvitePolicy.off)));

      expect(radioGroup(tester).groupValue, MemberInvitePolicy.off);
      expect(
        find.textContaining("This app doesn't know the current setting."),
        findsNothing,
      );
    });

    testWidgets('choosing a policy submits it', (tester) async {
      await tester.pumpWidget(form(_household()));

      await tester.ensureVisible(
        find.byKey(
          EditHouseholdForm.policyOptionKey(MemberInvitePolicy.direct),
        ),
      );
      await tester.tap(
        find.byKey(
          EditHouseholdForm.policyOptionKey(MemberInvitePolicy.direct),
        ),
      );
      await tester.pump();
      await submit(tester);

      expect(submitted.single.memberInvitePolicy, MemberInvitePolicy.direct);
    });

    testWidgets('Save is disabled offline and says why, and offline leaves '
        'the form untouched', (tester) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      await tester.pumpWidget(form(_household(), offline: offline));
      await tester.enterText(find.byKey(EditHouseholdForm.nameFieldKey), '  ');
      await tester.pump();

      final save = find.byKey(EditHouseholdForm.submitButtonKey);
      await tester.ensureVisible(save);
      await tester.pump();
      expect(tester.widget<BgeSubmitButton>(save).onPressed, isNull);
      expect(
        tester.getSemantics(save),
        matchesSemantics(
          label: 'Save changes',
          hint: _onlineOnlyCopy,
          isButton: true,
          hasEnabledState: true,
        ),
      );
      // Under Save, and once more under the language button.
      expect(
        find.descendant(
          of: find.byType(BgeFormActions),
          matching: find.text(_onlineOnlyCopy),
        ),
        findsOneWidget,
      );

      // The press neither submits nor marks the form touched, which would
      // show the blank name's error.
      await tester.tap(save, warnIfMissed: false);
      await tester.pump();
      expect(submitted, isEmpty);
      expect(find.text('Enter a name for your household.'), findsNothing);

      offline.value = false;
      await tester.pump();

      expect(tester.widget<BgeSubmitButton>(save).onPressed, isNotNull);
      expect(find.text(_onlineOnlyCopy), findsNothing);
      expect(find.text('Enter a name for your household.'), findsNothing);
      await submit(tester);
      expect(find.text('Enter a name for your household.'), findsOneWidget);
    });

    testWidgets('Enter in the last field submits only while online', (
      tester,
    ) async {
      final offline = ValueNotifier(true);
      addTearDown(offline.dispose);
      await tester.pumpWidget(form(_household(), offline: offline));
      await tester.tap(find.byKey(EditHouseholdForm.descriptionFieldKey));
      await tester.pump();

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(submitted, isEmpty);

      // Done closes the keyboard, so the field is entered again.
      offline.value = false;
      await tester.tap(find.byKey(EditHouseholdForm.descriptionFieldKey));
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(submitted, hasLength(1));
    });

    testWidgets('each option says what it means', (tester) async {
      await tester.pumpWidget(form(_household()));

      expect(
        find.text(
          'Owners and admins can always invite, and guests never can. A '
          "stricter policy also reaches members' invites still waiting: one "
          'it would not allow can no longer be approved or accepted, unless '
          'an owner or admin already approved it.',
        ),
        findsOneWidget,
      );
      const options = {
        MemberInvitePolicy.direct: (
          'Members invite directly',
          "A member's invite goes straight to the person invited.",
        ),
        MemberInvitePolicy.needsApproval: (
          'Members invite with approval',
          "An owner or admin approves each member's invite before the "
              'person invited sees it.',
        ),
        MemberInvitePolicy.off: (
          'Only owners and admins invite',
          "Members can't invite.",
        ),
      };
      for (final MapEntry(key: policy, value: (title, detail))
          in options.entries) {
        final option = find.byKey(EditHouseholdForm.policyOptionKey(policy));
        expect(
          find.descendant(of: option, matching: find.text(title)),
          findsOneWidget,
          reason: '$policy title',
        );
        expect(
          find.descendant(of: option, matching: find.text(detail)),
          findsOneWidget,
          reason: '$policy detail',
        );
      }
      // Only the known policies are offered.
      expect(find.byType(RadioListTile<MemberInvitePolicy?>), findsNWidgets(3));
    });

    testWidgets('a focused policy option is ringed (#758)', (tester) async {
      await tester.pumpWidget(form(_household(policy: MemberInvitePolicy.off)));

      expect(
        await keyboardFocusShowsRing(
          tester,
          find
              .descendant(
                of: find.byKey(
                  EditHouseholdForm.policyOptionKey(MemberInvitePolicy.direct),
                ),
                matching: find.byType(Text),
              )
              .first,
        ),
        isTrue,
      );
    });

    testWidgets('a focused leave-it-as-it-is option is ringed (#758)', (
      tester,
    ) async {
      await tester.pumpWidget(
        form(_household(policy: MemberInvitePolicy.unknown)),
      );

      expect(
        await keyboardFocusShowsRing(
          tester,
          find
              .descendant(
                of: find.byKey(EditHouseholdForm.policyUnchangedKey),
                matching: find.byType(Text),
              )
              .first,
        ),
        isTrue,
      );
    });

    testWidgets('the fields and options are read-only while submitting', (
      tester,
    ) async {
      await tester.pumpWidget(form(_household(), submitting: true));

      final name = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(EditHouseholdForm.nameFieldKey),
          matching: find.byType(TextField),
        ),
      );
      expect(name.readOnly, isTrue);
      expect(find.text('Saving…'), findsOneWidget);

      // Read-only, never disabled (STYLE_GUIDE, "In-flight forms"): the
      // option stays in the focus order and ignores the change.
      final off = find.byKey(
        EditHouseholdForm.policyOptionKey(MemberInvitePolicy.off),
      );
      expect(
        tester.widget<RadioListTile<MemberInvitePolicy?>>(off).enabled,
        isNot(isFalse),
      );
      await tester.ensureVisible(off);
      await tester.tap(off);
      await tester.pump();
      expect(radioGroup(tester).groupValue, MemberInvitePolicy.needsApproval);
    });
  });

  // #123: who can see the household, its language, and who can open its
  // game pool.
  group('reach, language and game pool reach', () {
    testWidgets('reach, language and game pool reach start from the '
        'household', (tester) async {
      await tester.pumpWidget(
        form(_household(reach: Reach.friends, language: _portuguese)),
      );

      expect(reachChosen(tester), Reach.friends);
      expect(gamePoolChosen(tester), Reach.private);
      expect(find.text('Portuguese (Brazil)'), findsOneWidget);
      expect(find.text(_noRemoveCopy), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, 'Choose a language'),
        findsOneWidget,
      );

      // Each read, so neither offers to leave it as it is, and only the
      // rungs the server takes are offered.
      expect(reachUnchanged, findsNothing);
      expect(gamePoolUnchanged, findsNothing);
      expect(listedWith(tester, reachOption(Reach.private)), [
        EditHouseholdForm.reachOptionKey(Reach.private),
        EditHouseholdForm.reachOptionKey(Reach.friends),
      ]);
      expect(listedWith(tester, gamePoolOption(Reach.private)), [
        EditHouseholdForm.gamePoolReachOptionKey(Reach.private),
        EditHouseholdForm.gamePoolReachOptionKey(Reach.friends),
      ]);

      // After the description and before the invite policy, in this order.
      final tops = [
        for (final finder in [
          find.byKey(EditHouseholdForm.descriptionFieldKey),
          find.text('Who can see it'),
          find.text('Language'),
          find.text('Who can open the game pool'),
          find.text('Who can invite'),
        ])
          tester.getTopLeft(finder).dy,
      ];
      expect(tops, [...tops]..sort());

      await submit(tester);
      expect(submitted.single.reach, Reach.friends);
      expect(submitted.single.language, _portuguese);
      expect(submitted.single.gamePoolReach, Reach.private);
    });

    testWidgets('each reach option says what it means', (tester) async {
      await tester.pumpWidget(form(_household()));

      for (final (option, title, detail) in [
        (
          reachOption(Reach.friends),
          'Members and their friends',
          "Friends of anyone in the household can see it and who's in it "
              'too.',
        ),
        (
          gamePoolOption(Reach.friends),
          'Members and their friends',
          "Members' friends can open it too, and see only the games they "
              'could already see.',
        ),
      ]) {
        expect(
          find.descendant(of: option, matching: find.text(title)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: option, matching: find.text(detail)),
          findsOneWidget,
        );
      }
    });

    testWidgets('a household cached before reach was read offers to leave '
        'it as it is and sends no reach', (tester) async {
      // As a row cached before schema 26 reads: no reach, no language and
      // no game pool reach.
      final cached = _household(
        reach: Reach.unknown,
        gamePoolReach: Reach.unknown,
      );
      await tester.pumpWidget(form(cached));

      expect(listedWith(tester, reachUnchanged), [
        EditHouseholdForm.reachUnchangedKey,
        EditHouseholdForm.reachOptionKey(Reach.private),
        EditHouseholdForm.reachOptionKey(Reach.friends),
      ]);
      expect(
        find.descendant(
          of: reachUnchanged,
          matching: find.text('Leave it as it is'),
        ),
        findsOneWidget,
      );
      expect(reachChosen(tester), isNull);
      expect(gamePoolUnchanged, findsOneWidget);
      expect(gamePoolChosen(tester), isNull);
      // Never read, which is not the same as none.
      expect(find.text(_unreadCopy), findsOneWidget);
      expect(find.text('None set'), findsNothing);

      await submit(tester);

      expect(submitted.single.reach, isNull);
      expect(submitted.single.language, isNull);
      expect(submitted.single.gamePoolReach, isNull);
      // Saved untouched, nothing is sent at all.
      expect(await sentFor(tester, cached), isNull);
    });

    testWidgets('a household with no settings read offers to leave its game '
        'pool as it is', (tester) async {
      await tester.pumpWidget(form(_household(policy: null)));

      expect(reachUnchanged, findsNothing);
      expect(gamePoolUnchanged, findsOneWidget);
      expect(gamePoolChosen(tester), isNull);
    });

    testWidgets('a reach left as it is can be chosen, and left again', (
      tester,
    ) async {
      await tester.pumpWidget(
        form(_household(reach: Reach.unknown, gamePoolReach: Reach.unknown)),
      );

      await tapOn(tester, reachOption(Reach.friends));
      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(reachChosen(tester), Reach.friends);
      expect(gamePoolChosen(tester), Reach.friends);

      await tapOn(tester, gamePoolUnchanged);
      await tapOn(tester, reachUnchanged);
      expect(reachChosen(tester), isNull);
      expect(gamePoolChosen(tester), isNull);

      await submit(tester);
      expect(submitted.single.reach, isNull);
      expect(submitted.single.gamePoolReach, isNull);
    });

    testWidgets("a stored reach the form doesn't offer is shown and kept", (
      tester,
    ) async {
      // What this build reads once the server takes the whole ladder.
      final stored = _household(reach: Reach.public);
      await tester.pumpWidget(form(stored));

      expect(listedWith(tester, reachOption(Reach.private)), [
        EditHouseholdForm.reachOptionKey(Reach.private),
        EditHouseholdForm.reachOptionKey(Reach.friends),
        EditHouseholdForm.reachOptionKey(Reach.public),
      ]);
      expect(
        find.descendant(
          of: reachOption(Reach.public),
          matching: find.text('Everyone on this server'),
        ),
        findsOneWidget,
      );
      expect(reachChosen(tester), Reach.public);
      expect(reachUnchanged, findsNothing);

      // Chosen away and back, it can still be kept.
      await tapOn(tester, reachOption(Reach.friends));
      await tapOn(tester, reachOption(Reach.public));
      expect(reachChosen(tester), Reach.public);

      // An unrelated save hands it back, and it is not sent.
      await tester.enterText(
        find.byKey(EditHouseholdForm.nameFieldKey),
        'Annex',
      );
      await submit(tester);

      expect(submitted.single.reach, Reach.public);
      final update = await sentFor(tester, stored);
      expect(update?.name, 'Annex');
      expect(update?.reach, isNull);
      expect(update?.gamePoolReach, isNull);
    });

    testWidgets("a stored game pool reach the form doesn't offer is shown, "
        'and stays enabled while it is chosen', (tester) async {
      // Wider than the household: nothing the server should hold. Chosen,
      // it is never both checked and disabled.
      final stored = _household(
        reach: Reach.friends,
        gamePoolReach: Reach.public,
      );
      await tester.pumpWidget(form(stored));

      expect(listedWith(tester, gamePoolOption(Reach.private)), [
        EditHouseholdForm.gamePoolReachOptionKey(Reach.private),
        EditHouseholdForm.gamePoolReachOptionKey(Reach.friends),
        EditHouseholdForm.gamePoolReachOptionKey(Reach.public),
      ]);
      expect(gamePoolChosen(tester), Reach.public);
      expect(
        tile(tester, gamePoolOption(Reach.public)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsNothing);

      // An unrelated save leaves it alone.
      await tester.enterText(
        find.byKey(EditHouseholdForm.nameFieldKey),
        'Annex',
      );
      await submit(tester);
      final update = await sentFor(tester, stored);
      expect(update?.name, 'Annex');
      expect(update?.gamePoolReach, isNull);

      // Left for a rung within the household's reach, it is out of reach
      // like any other wider rung.
      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.friends);
      expect(tile(tester, gamePoolOption(Reach.public)).enabled, isFalse);
      expect(find.text(_cappedCopy), findsOneWidget);
    });

    testWidgets("the game pool's Friends is disabled while the household is "
        'Members only, with a line saying why', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(form(_household()));

      // Shown, with its name, and disabled: never hidden (STYLE_GUIDE §5).
      expect(tile(tester, gamePoolOption(Reach.friends)).enabled, isFalse);
      expect(
        tester.getSemantics(gamePoolOption(Reach.friends)),
        isSemantics(
          label:
              'Members and their friends\n'
              "Members' friends can open it too, and see only the games "
              'they could already see.',
          hasEnabledState: true,
          isEnabled: false,
          hasCheckedState: true,
          isChecked: false,
          hasTapAction: false,
        ),
      );
      expect(
        tile(tester, gamePoolOption(Reach.private)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsOneWidget);
      // The line is under the options it explains.
      expect(
        tester.getTopLeft(find.text(_cappedCopy)).dy,
        greaterThan(tester.getTopLeft(gamePoolOption(Reach.friends)).dy),
      );
      expect(find.text(_narrowedCopy), findsNothing);

      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.private);

      // The household's own options are never capped.
      expect(tile(tester, reachOption(Reach.friends)).enabled, isNot(isFalse));

      // Once the household reaches friends, so can its game pool.
      await tapOn(tester, reachOption(Reach.friends));
      expect(
        tile(tester, gamePoolOption(Reach.friends)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsNothing);
      expect(gamePoolChosen(tester), Reach.private);

      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.friends);

      await submit(tester);
      expect(submitted.single.reach, Reach.friends);
      expect(submitted.single.gamePoolReach, Reach.friends);
      handle.dispose();
    });

    testWidgets('a disabled game pool rung carries why as its hint', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(form(_household()));

      // The line under the options, read with the rung it disables.
      expect(
        tester.getSemantics(gamePoolOption(Reach.friends)),
        isSemantics(hint: _cappedCopy, isEnabled: false),
      );
      expect(
        tester
            .getSemantics(gamePoolOption(Reach.private))
            .getSemanticsData()
            .hint,
        isEmpty,
      );
      handle.dispose();
    });

    // The server keeps the game pool within the household's reach
    // (backend#367), so the rung read for the game pool is within a reach
    // this app could not read.
    testWidgets("with the household's reach not read, the game pool can go "
        'back to what it was read as', (tester) async {
      final stored = _household(
        reach: Reach.unknown,
        gamePoolReach: Reach.friends,
      );
      await tester.pumpWidget(form(stored));

      expect(reachChosen(tester), isNull);
      expect(gamePoolChosen(tester), Reach.friends);
      expect(
        tile(tester, gamePoolOption(Reach.friends)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsNothing);

      // Left for Members only, Friends is still there to come back to.
      await tapOn(tester, gamePoolOption(Reach.private));
      expect(gamePoolChosen(tester), Reach.private);
      expect(
        tile(tester, gamePoolOption(Reach.friends)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsNothing);

      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.friends);

      await submit(tester);
      expect(submitted.single.reach, isNull);
      expect(submitted.single.gamePoolReach, Reach.friends);
      expect(await sentFor(tester, stored), isNull);
    });

    testWidgets("with the household's reach not read, the game pool can't "
        'be chosen wider than it was read as', (tester) async {
      // Its game pool was read, as Members only.
      await tester.pumpWidget(form(_household(reach: Reach.unknown)));

      expect(reachChosen(tester), isNull);
      expect(gamePoolChosen(tester), Reach.private);
      expect(tile(tester, gamePoolOption(Reach.friends)).enabled, isFalse);
      expect(find.text(_cappedCopy), findsOneWidget);
      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.private);

      // A reach chosen for the household is what caps it from then on.
      await tapOn(tester, reachOption(Reach.friends));
      expect(
        tile(tester, gamePoolOption(Reach.friends)).enabled,
        isNot(isFalse),
      );
      expect(find.text(_cappedCopy), findsNothing);
    });

    testWidgets('with neither reach read, the game pool can be chosen no '
        'wider than Members only', (tester) async {
      await tester.pumpWidget(
        form(_household(reach: Reach.unknown, gamePoolReach: Reach.unknown)),
      );

      expect(gamePoolChosen(tester), isNull);
      expect(
        tile(tester, gamePoolOption(Reach.private)).enabled,
        isNot(isFalse),
      );
      expect(tile(tester, gamePoolOption(Reach.friends)).enabled, isFalse);
      expect(find.text(_cappedCopy), findsOneWidget);

      await tapOn(tester, gamePoolOption(Reach.friends));
      expect(gamePoolChosen(tester), isNull);
      await tapOn(tester, gamePoolOption(Reach.private));
      expect(gamePoolChosen(tester), Reach.private);
    });

    testWidgets('narrowing the household below the game pool moves the game '
        'pool down and says so', (tester) async {
      final handle = tester.ensureSemantics();
      final stored = _household(
        reach: Reach.friends,
        gamePoolReach: Reach.friends,
      );
      await tester.pumpWidget(form(stored));
      expect(find.text(_narrowedCopy), findsNothing);
      expect(find.text(_cappedCopy), findsNothing);

      await tester.ensureVisible(reachOption(Reach.private));
      await tester.tap(reachOption(Reach.private));
      // One frame: the game pool has already moved in the frame that
      // disables Friends, so no option is ever both chosen and disabled.
      await tester.pump();

      expect(reachChosen(tester), Reach.private);
      expect(gamePoolChosen(tester), Reach.private);
      expect(tile(tester, gamePoolOption(Reach.friends)).enabled, isFalse);
      expect(find.text(_cappedCopy), findsOneWidget);
      // Said as it appears: the user is on another control.
      expect(
        tester.getSemantics(find.text(_narrowedCopy)),
        isSemantics(label: _narrowedCopy, isLiveRegion: true),
      );
      expect(
        tester.getTopLeft(find.text(_narrowedCopy)).dy,
        greaterThan(tester.getTopLeft(gamePoolOption(Reach.friends)).dy),
      );

      await submit(tester);

      expect(submitted.single.reach, Reach.private);
      expect(submitted.single.gamePoolReach, Reach.private);
      // The save sends both, and nothing else.
      final update = await sentFor(tester, stored);
      expect(update?.reach, Reach.private);
      expect(update?.gamePoolReach, Reach.private);
      expect(update?.name, isNull);
      expect(update?.memberInvitePolicy, isNull);
      expect(update?.language, isNull);
      handle.dispose();
    });

    testWidgets('widening the household again puts the game pool back', (
      tester,
    ) async {
      // The form narrowed it, not the user: an option tried and undone,
      // as the arrow keys do in passing, must not change the game pool.
      final stored = _household(
        reach: Reach.friends,
        gamePoolReach: Reach.friends,
      );
      await tester.pumpWidget(form(stored));

      await tapOn(tester, reachOption(Reach.private));
      expect(gamePoolChosen(tester), Reach.private);
      expect(find.text(_narrowedCopy), findsOneWidget);

      await tapOn(tester, reachOption(Reach.friends));

      expect(gamePoolChosen(tester), Reach.friends);
      expect(find.text(_narrowedCopy), findsNothing);
      expect(find.text(_cappedCopy), findsNothing);
      await submit(tester);
      expect(await sentFor(tester, stored), isNull);
    });

    testWidgets('the game pool follows the household back up only as far as '
        'it reached before', (tester) async {
      // Every rung stored is one the form doesn't offer yet.
      await tester.pumpWidget(
        form(_household(reach: Reach.public, gamePoolReach: Reach.public)),
      );

      await tapOn(tester, reachOption(Reach.private));
      expect(gamePoolChosen(tester), Reach.private);
      expect(find.text(_narrowedCopy), findsOneWidget);

      // Still narrower than it was.
      await tapOn(tester, reachOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.friends);
      expect(find.text(_narrowedCopy), findsOneWidget);

      await tapOn(tester, reachOption(Reach.public));
      expect(gamePoolChosen(tester), Reach.public);
      expect(find.text(_narrowedCopy), findsNothing);
      expect(
        tile(tester, gamePoolOption(Reach.public)).enabled,
        isNot(isFalse),
      );
    });

    testWidgets('a game pool the user then chooses is not put back', (
      tester,
    ) async {
      await tester.pumpWidget(
        form(_household(reach: Reach.public, gamePoolReach: Reach.public)),
      );
      await tapOn(tester, reachOption(Reach.friends));
      expect(gamePoolChosen(tester), Reach.friends);
      expect(find.text(_narrowedCopy), findsOneWidget);

      // Their own choice now, so the note about the form's goes.
      await tapOn(tester, gamePoolOption(Reach.private));
      expect(find.text(_narrowedCopy), findsNothing);

      await tapOn(tester, reachOption(Reach.public));
      expect(gamePoolChosen(tester), Reach.private);
      expect(find.text(_narrowedCopy), findsNothing);
    });

    testWidgets('a game pool left as it is stays so when the household '
        'narrows', (tester) async {
      // Not read, so there is nothing to compare: the server lowers it
      // itself when it must.
      await tester.pumpWidget(
        form(_household(reach: Reach.friends, gamePoolReach: Reach.unknown)),
      );

      await tapOn(tester, reachOption(Reach.private));

      expect(gamePoolChosen(tester), isNull);
      expect(find.text(_narrowedCopy), findsNothing);
      expect(tile(tester, gamePoolOption(Reach.friends)).enabled, isFalse);
      expect(find.text(_cappedCopy), findsOneWidget);
    });

    testWidgets('choosing a language shows its name and submits it', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      listing([_french, _portuguese]);
      final stored = _household();
      await tester.pumpWidget(form(stored));
      expect(find.text('None set'), findsOneWidget);

      await openPicker(tester);
      expect(languages.calls, ['fetchLanguageTags(null, 1)']);
      expect(
        find.descendant(
          of: find.byType(LanguageTagPickerDialog),
          matching: find.text('Household language'),
        ),
        findsOneWidget,
      );
      await pick(tester, _portuguese);

      expect(find.byType(LanguageTagPickerDialog), findsNothing);
      expect(find.text('None set'), findsNothing);
      // Said as it changes.
      expect(
        tester.getSemantics(find.text('Portuguese (Brazil)')),
        isSemantics(label: 'Portuguese (Brazil)', isLiveRegion: true),
      );

      await submit(tester);

      expect(submitted.single.language, _portuguese);
      final update = await sentFor(tester, stored);
      expect(update?.language, _portuguese);
      expect(update?.name, isNull);
      expect(update?.reach, isNull);
      handle.dispose();
    });

    testWidgets('a language can be changed, and a closed picker keeps the '
        'one there', (tester) async {
      listing([_french, _portuguese]);
      await tester.pumpWidget(form(_household(language: _french)));
      expect(find.text('French'), findsOneWidget);

      await openPicker(tester);
      await tester.tap(find.byKey(LanguageTagPickerDialog.cancelKey));
      await tester.pumpAndSettle();
      expect(find.text('French'), findsOneWidget);

      await openPicker(tester);
      await pick(tester, _portuguese);
      expect(find.text('French'), findsNothing);
      expect(find.text('Portuguese (Brazil)'), findsOneWidget);

      await submit(tester);
      expect(submitted.single.language, _portuguese);
    });

    // The picker's barrier takes the page's semantics away, and they come
    // back as new nodes when it closes, where a live region is read out
    // again. Only what changed while it was up is to be said.
    testWidgets('the language shown is said when a pick changes it, and not '
        'as the form opens or a picker closes unused', (tester) async {
      final handle = tester.ensureSemantics();
      listing([_french, _portuguese]);
      await tester.pumpWidget(form(_household(language: _french)));

      expect(
        tester.getSemantics(find.text('French')),
        isSemantics(label: 'French', isLiveRegion: false),
      );

      await openPicker(tester);
      await tester.tap(find.byKey(LanguageTagPickerDialog.cancelKey));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('French')),
        isSemantics(label: 'French', isLiveRegion: false),
      );

      await openPicker(tester);
      await pick(tester, _portuguese);
      expect(
        tester.getSemantics(find.text('Portuguese (Brazil)')),
        isSemantics(label: 'Portuguese (Brazil)', isLiveRegion: true),
      );

      // Said once: opened again and closed unused, it is not said again.
      await openPicker(tester);
      await tester.tap(find.byKey(LanguageTagPickerDialog.cancelKey));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('Portuguese (Brazil)')),
        isSemantics(label: 'Portuguese (Brazil)', isLiveRegion: false),
      );
      handle.dispose();
    });

    testWidgets('a narrowed game pool said before the picker opened is not '
        'said again when it closes', (tester) async {
      final handle = tester.ensureSemantics();
      listing([_portuguese]);
      await tester.pumpWidget(
        form(_household(reach: Reach.friends, gamePoolReach: Reach.friends)),
      );
      await tapOn(tester, reachOption(Reach.private));
      expect(
        tester.getSemantics(find.text(_narrowedCopy)),
        isSemantics(label: _narrowedCopy, isLiveRegion: true),
      );

      await openPicker(tester);
      await pick(tester, _portuguese);

      // Still shown, and no longer news.
      expect(
        tester.getSemantics(find.text(_narrowedCopy)),
        isSemantics(label: _narrowedCopy, isLiveRegion: false),
      );

      // Narrowed anew, it is said anew.
      await tapOn(tester, reachOption(Reach.friends));
      expect(find.text(_narrowedCopy), findsNothing);
      await tapOn(tester, reachOption(Reach.private));
      expect(
        tester.getSemantics(find.text(_narrowedCopy)),
        isSemantics(label: _narrowedCopy, isLiveRegion: true),
      );
      handle.dispose();
    });

    testWidgets('the language row says whether one is set, and whether it '
        'was read at all', (tester) async {
      const wordings = ['None set', _notLoadedCopy, _unreadCopy, 'French'];
      for (final (name, household, words) in [
        ('read, with none', _household(), 'None set'),
        ('read, with one', _household(language: _french), 'French'),
        (
          'named, without its name',
          _household(languageTagId: 'lt_pt'),
          _notLoadedCopy,
        ),
        // As a row cached before schema 26 reads: its language was never
        // read, and so is not known to be none.
        (
          'never read',
          _household(reach: Reach.unknown, gamePoolReach: Reach.unknown),
          _unreadCopy,
        ),
        // An id says one is set, whatever else was read.
        (
          'named, with the reach not read',
          _household(reach: Reach.unknown, languageTagId: 'lt_pt'),
          _notLoadedCopy,
        ),
      ]) {
        // The form reads its household once, so each gets a form of its own.
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(form(household));

        expect(
          [
            for (final wording in wordings)
              if (find.text(wording).evaluate().isNotEmpty) wording,
          ],
          [words],
          reason: name,
        );
      }
    });

    testWidgets("a language whose name isn't on this device says it is set", (
      tester,
    ) async {
      // What an update's answer leaves when it names a tag this device
      // never read the name of.
      listing([_portuguese]);
      final stored = _household(languageTagId: 'lt_pt');
      await tester.pumpWidget(form(stored));

      expect(find.text(_notLoadedCopy), findsOneWidget);
      expect(find.text('None set'), findsNothing);
      await submit(tester);
      expect(submitted.single.language, isNull);

      // Picked, the one it already has shows its name, and is sent so the
      // answer caches the name.
      await openPicker(tester);
      await pick(tester, _portuguese);
      expect(find.text('Portuguese (Brazil)'), findsOneWidget);
      expect(find.text(_notLoadedCopy), findsNothing);
      await submit(tester);
      expect((await sentFor(tester, stored))?.language, _portuguese);
    });

    testWidgets('the language button says what it is for, and its note', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(form(_household()));

      // The note reaches a keyboard or screen-reader user at the button,
      // and is read once: the drawn line is left out.
      expect(
        tester.getSemantics(languageButton),
        isSemantics(
          label: 'Choose a language',
          hint: _noRemoveCopy,
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(find.bySemanticsLabel(_noRemoveCopy), findsNothing);
      handle.dispose();
    });

    testWidgets('the language button is unavailable offline and the form '
        'keeps its values', (tester) async {
      final handle = tester.ensureSemantics();
      final offline = ValueNotifier(false);
      addTearDown(offline.dispose);
      await tester.pumpWidget(
        form(
          _household(reach: Reach.friends, language: _french),
          offline: offline,
        ),
      );
      await tester.enterText(
        find.byKey(EditHouseholdForm.nameFieldKey),
        'Annex',
      );
      await tapOn(tester, gamePoolOption(Reach.friends));

      offline.value = true;
      await tester.pump();
      await tester.ensureVisible(languageButton);
      await tester.pump();

      // Disabled, named, and saying why: a direct read, like Save's write.
      expect(tester.widget<OutlinedButton>(languageButton).onPressed, isNull);
      expect(
        tester.getSemantics(languageButton),
        isSemantics(
          label: 'Choose a language',
          hint: '$_onlineOnlyCopy\n$_noRemoveCopy',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      final note = find.descendant(
        of: find.ancestor(
          of: languageButton,
          matching: find.byType(BgeOnlineOnly),
        ),
        matching: find.text(_onlineOnlyCopy),
      );
      expect(note, findsOneWidget);

      await tester.tap(languageButton, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(LanguageTagPickerDialog), findsNothing);
      expect(languages.calls, isEmpty);

      // Everything typed and chosen is still there, offline and back on.
      void expectKept() {
        expect(fieldText(tester, EditHouseholdForm.nameFieldKey), 'Annex');
        expect(reachChosen(tester), Reach.friends);
        expect(gamePoolChosen(tester), Reach.friends);
        expect(find.text('French'), findsOneWidget);
      }

      expectKept();

      offline.value = false;
      await tester.pump();

      expect(
        tester.widget<OutlinedButton>(languageButton).onPressed,
        isNotNull,
      );
      expect(note, findsNothing);
      expectKept();
      handle.dispose();
    });

    testWidgets("a picker that can't read the languages leaves the form as "
        'typed', (tester) async {
      languages.onFetchLanguageTags = (_, _, _) async =>
          throw languageUnreachable();
      await tester.pumpWidget(form(_household(language: _french)));
      await tester.enterText(
        find.byKey(EditHouseholdForm.nameFieldKey),
        'Annex',
      );

      await openPicker(tester);

      // The picker's own failure, with its way to try again.
      expect(find.byKey(LanguageTagPickerDialog.errorKey), findsOneWidget);
      expect(find.byKey(LanguageTagPickerDialog.retryKey), findsOneWidget);

      await tester.tap(find.byKey(LanguageTagPickerDialog.cancelKey));
      await tester.pumpAndSettle();

      expect(fieldText(tester, EditHouseholdForm.nameFieldKey), 'Annex');
      expect(find.text('French'), findsOneWidget);
      await submit(tester);
      expect(submitted.single.name, 'Annex');
      expect(submitted.single.language, _french);
    });

    testWidgets('while submitting, the options and the language button '
        'ignore input but keep focus', (tester) async {
      final handle = tester.ensureSemantics();
      listing([_portuguese]);
      final household = _household(
        reach: Reach.friends,
        gamePoolReach: Reach.friends,
      );
      await tester.pumpWidget(form(household));
      final button = tester.widget<OutlinedButton>(languageButton).focusNode!
        ..requestFocus();
      await tester.pump();
      expect(button.hasPrimaryFocus, isTrue);

      // The save starts under the focused button.
      await tester.pumpWidget(form(household, submitting: true));
      await tester.pump();

      // Read-only, never disabled (STYLE_GUIDE, "In-flight forms"): it
      // keeps the focus, says it isn't available, and ignores a press.
      expect(button.hasPrimaryFocus, isTrue);
      expect(
        tester.widget<OutlinedButton>(languageButton).onPressed,
        isNotNull,
      );
      expect(
        tester.getSemantics(languageButton),
        isSemantics(
          label: 'Choose a language',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: true,
          isFocused: true,
          hasTapAction: false,
        ),
      );
      // Pumped by hand: Save's spinner never settles.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.ensureVisible(languageButton);
      await tester.tap(languageButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(LanguageTagPickerDialog), findsNothing);
      expect(languages.calls, isEmpty);
      expect(button.hasPrimaryFocus, isTrue);

      // The options stay in the focus order, and ignore a tap and the
      // arrow keys.
      for (final (name, option, other) in [
        ('reach', reachOption(Reach.friends), reachOption(Reach.private)),
        (
          'game pool',
          gamePoolOption(Reach.friends),
          gamePoolOption(Reach.private),
        ),
      ]) {
        expect(tile(tester, other).enabled, isNot(isFalse), reason: name);
        final node = tile(tester, option).focusNode!..requestFocus();
        await tester.pump();
        expect(node.hasFocus, isTrue, reason: '$name takes focus');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        await tapOn(tester, other);
      }
      expect(reachChosen(tester), Reach.friends);
      expect(gamePoolChosen(tester), Reach.friends);
      expect(find.text(_narrowedCopy), findsNothing);
      handle.dispose();
    });

    testWidgets('a focused reach option is ringed (#758)', (tester) async {
      await tester.pumpWidget(form(_household(reach: Reach.friends)));

      for (final option in [
        reachOption(Reach.friends),
        gamePoolOption(Reach.friends),
      ]) {
        expect(
          await keyboardFocusShowsRing(
            tester,
            find.descendant(of: option, matching: find.byType(Text)).first,
          ),
          isTrue,
        );
      }
    });
  });
}
