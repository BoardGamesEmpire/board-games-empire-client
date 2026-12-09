import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

const _prefix = 'test.reach';

/// Pins the household reach options (#123): the rungs offered, in ladder
/// order; a stored rung the form doesn't offer, kept in its place; the
/// leading choice that leaves the reach as it is; a rung another control
/// makes unavailable, disabled and never hidden (STYLE_GUIDE §5); and
/// read-only while a submission is in flight (STYLE_GUIDE §4).
void main() {
  late List<Reach?> changes;

  setUp(() => changes = []);

  /// The options over a value the harness keeps, as a form's control does.
  /// [isDisabled] is read from a notifier so a test can disable a rung under
  /// the user.
  Widget harness({
    Reach? value = Reach.private,
    List<Reach> offered = householdReachesOffered,
    Reach? current,
    bool offerUnchanged = false,
    ValueNotifier<bool Function(Reach)?>? isDisabled,
    bool readOnly = false,
    String? disabledReason,
    ThemeData? theme,
  }) {
    var chosen = value;
    final disabled = isDisabled ?? ValueNotifier<bool Function(Reach)?>(null);
    return MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
      supportedLocales: HouseholdLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Builder(
            builder: (context) {
              final l10n = HouseholdLocalizations.of(context);
              return ValueListenableBuilder<bool Function(Reach)?>(
                valueListenable: disabled,
                builder: (context, isDisabled, _) => StatefulBuilder(
                  builder: (context, setState) => HouseholdReachOptions(
                    keyPrefix: _prefix,
                    value: chosen,
                    offered: offered,
                    current: current,
                    offerUnchanged: offerUnchanged,
                    isDisabled: isDisabled,
                    readOnly: readOnly,
                    disabledReason: disabledReason,
                    copy: (reach) => householdReachCopy(l10n, reach),
                    onChanged: (reach) {
                      changes.add(reach);
                      setState(() => chosen = reach);
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Finder option(Reach reach) =>
      find.byKey(HouseholdReachOptions.optionKey(_prefix, reach));

  final unchanged = find.byKey(HouseholdReachOptions.unchangedKey(_prefix));

  RadioGroup<Reach?> radioGroup(WidgetTester tester) =>
      tester.widget(find.byType(RadioGroup<Reach?>));

  RadioListTile<Reach?> tile(WidgetTester tester, Finder finder) =>
      tester.widget<RadioListTile<Reach?>>(finder);

  Future<void> tapOn(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  /// The tiles' keys, top to bottom.
  List<Key?> listed(WidgetTester tester) {
    final tiles = find.byType(RadioListTile<Reach?>).evaluate().toList()
      ..sort(
        (a, b) => tester
            .getTopLeft(find.byWidget(a.widget))
            .dy
            .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
      );
    return [for (final e in tiles) e.widget.key];
  }

  group('householdReachCopy and gamePoolReachCopy', () {
    testWidgets('every ladder rung has household and game pool copy', (
      tester,
    ) async {
      late HouseholdLocalizations l10n;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: HouseholdLocalizations.localizationsDelegates,
          supportedLocales: HouseholdLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              l10n = HouseholdLocalizations.of(context);
              return const SizedBox();
            },
          ),
        ),
      );

      for (final reach in Reach.ladder) {
        for (final (name, copy) in [
          ('household', householdReachCopy(l10n, reach)),
          ('game pool', gamePoolReachCopy(l10n, reach)),
        ]) {
          expect(copy, isNotNull, reason: '$name $reach');
          expect(copy!.label, isNotEmpty, reason: '$name $reach label');
          expect(copy.detail, isNotEmpty, reason: '$name $reach detail');
        }
      }
      expect(householdReachCopy(l10n, Reach.unknown), isNull);
      expect(gamePoolReachCopy(l10n, Reach.unknown), isNull);
      expect(householdReachCopy(l10n, Reach.private)?.label, 'Members only');
      expect(
        gamePoolReachCopy(l10n, Reach.friends)?.detail,
        "Members' friends can open it too, and see only the games they could "
        'already see.',
      );
    });
  });

  group('HouseholdReachOptions', () {
    testWidgets('lists only the offered rungs in ladder order', (tester) async {
      // Offered out of order: the ladder sets the order, not the list.
      await tester.pumpWidget(
        harness(offered: const [Reach.public, Reach.friends, Reach.private]),
      );

      expect(listed(tester), [
        HouseholdReachOptions.optionKey(_prefix, Reach.private),
        HouseholdReachOptions.optionKey(_prefix, Reach.friends),
        HouseholdReachOptions.optionKey(_prefix, Reach.public),
      ]);
      expect(option(Reach.friendsOfFriends), findsNothing);
      expect(option(Reach.extendedNetwork), findsNothing);
      expect(unchanged, findsNothing);

      // Each says what it means, under its name.
      expect(
        find.descendant(
          of: option(Reach.friends),
          matching: find.text('Members and their friends'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: option(Reach.friends),
          matching: find.text(
            "Friends of anyone in the household can see it and who's in it "
            'too.',
          ),
        ),
        findsOneWidget,
      );
      expect(radioGroup(tester).groupValue, Reach.private);
    });

    testWidgets('a current rung not offered is listed in its ladder place', (
      tester,
    ) async {
      await tester.pumpWidget(
        harness(value: Reach.friendsOfFriends, current: Reach.friendsOfFriends),
      );

      expect(listed(tester), [
        HouseholdReachOptions.optionKey(_prefix, Reach.private),
        HouseholdReachOptions.optionKey(_prefix, Reach.friends),
        HouseholdReachOptions.optionKey(_prefix, Reach.friendsOfFriends),
      ]);
      expect(radioGroup(tester).groupValue, Reach.friendsOfFriends);

      // Chosen away and back, it can still be kept.
      await tapOn(tester, option(Reach.private));
      await tapOn(tester, option(Reach.friendsOfFriends));
      expect(changes, [Reach.private, Reach.friendsOfFriends]);
      expect(radioGroup(tester).groupValue, Reach.friendsOfFriends);
    });

    testWidgets('a current rung that is offered, or unknown, adds nothing', (
      tester,
    ) async {
      await tester.pumpWidget(harness(current: Reach.friends));
      expect(find.byType(RadioListTile<Reach?>), findsNWidgets(2));

      await tester.pumpWidget(harness(current: Reach.unknown));
      expect(find.byType(RadioListTile<Reach?>), findsNWidgets(2));
    });

    testWidgets('offerUnchanged adds a leading choice that keeps the value '
        'null', (tester) async {
      await tester.pumpWidget(harness(value: null, offerUnchanged: true));

      expect(listed(tester), [
        HouseholdReachOptions.unchangedKey(_prefix),
        HouseholdReachOptions.optionKey(_prefix, Reach.private),
        HouseholdReachOptions.optionKey(_prefix, Reach.friends),
      ]);
      expect(
        find.descendant(
          of: unchanged,
          matching: find.text('Leave it as it is'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: unchanged,
          matching: find.text('The household keeps the setting it has now.'),
        ),
        findsOneWidget,
      );
      expect(radioGroup(tester).groupValue, isNull);

      await tapOn(tester, option(Reach.friends));
      await tapOn(tester, unchanged);
      expect(changes, [Reach.friends, null]);
      expect(radioGroup(tester).groupValue, isNull);
    });

    testWidgets('a disabled rung is shown, disabled, and not chosen by a '
        'tap', (tester) async {
      final handle = tester.ensureSemantics();
      // With a rung after the disabled one, so the arrow keys have one to
      // go to past it.
      await tester.pumpWidget(
        harness(
          offered: const [Reach.private, Reach.friends, Reach.public],
          isDisabled: ValueNotifier((reach) => reach == Reach.friends),
        ),
      );

      // Shown, with its name, and disabled: never hidden (STYLE_GUIDE §5).
      expect(option(Reach.friends), findsOneWidget);
      expect(tile(tester, option(Reach.friends)).enabled, isFalse);
      expect(tile(tester, option(Reach.private)).enabled, isNot(isFalse));
      expect(
        tester.getSemantics(option(Reach.friends)),
        isSemantics(
          label:
              'Members and their friends\n'
              "Friends of anyone in the household can see it and who's in it "
              'too.',
          hasEnabledState: true,
          isEnabled: false,
          isInMutuallyExclusiveGroup: true,
          hasCheckedState: true,
          isChecked: false,
          // A screen reader can't choose it either.
          hasTapAction: false,
        ),
      );

      await tapOn(tester, option(Reach.friends));
      expect(changes, isEmpty);
      expect(radioGroup(tester).groupValue, Reach.private);

      // Nor by the arrow keys, which pass over it.
      tile(tester, option(Reach.private)).focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(changes, [Reach.public]);
      expect(radioGroup(tester).groupValue, Reach.public);

      handle.dispose();
    });

    testWidgets('a disabled rung carries the reason as its hint', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          isDisabled: ValueNotifier((reach) => reach == Reach.friends),
          disabledReason: 'Wider than the household',
        ),
      );

      // The reason the caller's line gives, read with the rung itself
      // (STYLE_GUIDE, "Online-only controls").
      expect(
        tester.getSemantics(option(Reach.friends)),
        isSemantics(hint: 'Wider than the household', isEnabled: false),
      );
      expect(
        tester.getSemantics(option(Reach.private)).getSemanticsData().hint,
        isEmpty,
      );

      handle.dispose();
    });

    testWidgets("a focused rung that becomes disabled keeps the user's "
        'place (#741)', (tester) async {
      final isDisabled = ValueNotifier<bool Function(Reach)?>(null);
      await tester.pumpWidget(harness(isDisabled: isDisabled));
      tile(tester, option(Reach.friends)).focusNode!.requestFocus();
      await tester.pump();

      isDisabled.value = (reach) => reach == Reach.friends;
      await tester.pump();

      final park = Focus.of(
        tester.element(
          find.ancestor(
            of: option(Reach.friends),
            matching: find.byType(BgeRowFocusRing),
          ),
        ),
      );
      expect(park.hasPrimaryFocus, isTrue);

      isDisabled.value = null;
      await tester.pump();
      await tester.pump();
      expect(tile(tester, option(Reach.friends)).focusNode!.hasFocus, isTrue);
    });

    testWidgets('read-only keeps every option focusable and ignores a '
        'change', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(value: null, offerUnchanged: true, readOnly: true),
      );

      // Read-only, never disabled (STYLE_GUIDE, "In-flight forms").
      for (final (name, finder) in [
        ('leave it as it is', unchanged),
        ('private', option(Reach.private)),
        ('friends', option(Reach.friends)),
      ]) {
        expect(tile(tester, finder).enabled, isNot(isFalse), reason: name);
        final node = tile(tester, finder).focusNode!..requestFocus();
        await tester.pump();
        expect(node.hasFocus, isTrue, reason: '$name takes focus');
      }

      await tapOn(tester, option(Reach.friends));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();

      // A screen reader's tap reaches the option, which stays enabled, and
      // is ignored the same way.
      final friends = tester.getSemantics(option(Reach.friends));
      expect(friends, isSemantics(hasTapAction: true, isEnabled: true));
      friends.owner!.performAction(friends.id, SemanticsAction.tap);
      await tester.pump();

      expect(changes, isEmpty);
      expect(radioGroup(tester).groupValue, isNull);

      handle.dispose();
    });

    testWidgets('a focused option is ringed (#758)', (tester) async {
      await tester.pumpWidget(harness(value: null, offerUnchanged: true));

      for (final finder in [unchanged, option(Reach.friends)]) {
        expect(
          await keyboardFocusShowsRing(
            tester,
            find.descendant(of: finder, matching: find.byType(Text)).first,
          ),
          isTrue,
        );
      }
    });
  });

  group('accessibility audit', () {
    auditScreen(
      'HouseholdReachOptions',
      build: (theme) => harness(theme: theme),
    );

    // Every kind of option at once: leave-as-it-is, a kept rung the form
    // doesn't offer, and a rung another control disables, whose dimmed label
    // passes only while its node says disabled.
    auditScreen(
      'HouseholdReachOptions, with every kind of option',
      build: (theme) => harness(
        theme: theme,
        value: null,
        offerUnchanged: true,
        current: Reach.public,
        isDisabled: ValueNotifier((reach) => reach == Reach.friends),
      ),
    );

    auditScreen(
      'HouseholdReachOptions, read-only',
      build: (theme) => harness(theme: theme, readOnly: true),
    );
  });
}
