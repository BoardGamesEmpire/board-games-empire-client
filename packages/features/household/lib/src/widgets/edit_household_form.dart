import 'dart:async';

import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/widgets/household_reach_copy.dart';
import 'package:household/src/widgets/household_reach_options.dart';
import 'package:language_picker/language_picker.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The household edit form (#476): the name and description, as the create
/// form takes them, who can see the household, its language and who can
/// open its game pool (#123), and the member invite policy as a three-way
/// choice that says what each option means.
///
/// Works as `CreateHouseholdForm` does: it owns its [FormGroup], trims on
/// submit, hands a blank description back as null, and goes read-only while
/// submitting.
///
/// The values come from [initial] once, in `initState`. A later [initial]
/// is ignored, so a household read again under the open form never
/// replaces what was typed.
///
/// The cached policy is preselected. When there is none, or it is one this
/// client does not know, a note says so and a fourth option, to leave it as
/// it is, comes first and is chosen. Choosing it again after another undoes
/// that choice: submitting with it leaves the policy as the server has it.
///
/// ## Who can see it, and who can open the game pool
///
/// Each is a `HouseholdReachOptions` over `householdReachesOffered`, with
/// the cached rung chosen. A cached rung the form doesn't offer is listed
/// too, so it can be kept, and one this client could not read gets the
/// leading option that leaves it as it is, chosen. The form hands over what
/// each holds, and null for one left as it is.
///
/// The game pool can't reach further than the household. A rung wider than
/// the household's reach, as this form holds it, is disabled, with a line
/// under the options saying why; the rung the game pool already holds never
/// is, so no option is both chosen and disabled. With a reach this client
/// could not read, left as it is, the game pool can be chosen as wide as
/// the cache held it: the server keeps it within the household's reach
/// (backend#367), so that rung is within the one not read, and a user who
/// leaves it can come back. With neither read, only Members only can be
/// chosen.
///
/// Choosing a narrower reach for the household moves a wider game pool down
/// to it in the same frame, and a line under the options says so, in a live
/// region: the user is on another control. The server would lower it in the
/// same write anyway. The form remembers what the game pool held, and puts
/// it back, as far as the household reaches, when the household widens
/// again: an option tried and undone, as the arrow keys do in passing,
/// changes nothing. A game pool the user then chooses themselves is theirs,
/// and stays.
///
/// ## Language
///
/// The row shows the language picked, or the cached one. With neither, it
/// says that one is set, where the cache names it without its name; that it
/// is not loaded, for a household cached before this client read reach and
/// language, whose language is unknown and not none; and otherwise that
/// none is set. A household whose reach is a rung newer than this build
/// reads as not loaded too, with no language: nothing on the row tells the
/// two apart, though today's server sends only rungs this build knows.
///
/// Choose a language opens the shared picker over [languages] and takes its
/// answer; nothing removes a language yet (#1269). The picker reads the
/// server, so the button is online-only, as Save is. Its note is its hint,
/// drawn once and left out of the semantics tree there.
///
/// ## What is said
///
/// The language shown is a live region once a pick changes it, so the pick
/// is said as the picker closes, and the line about a narrowed game pool is
/// one from when it appears. Neither stays one under the picker: its
/// barrier takes this page's semantics away, they come back as new nodes
/// when it closes, and a live region among them would be read out again.
class EditHouseholdForm extends StatefulWidget {
  const EditHouseholdForm({
    required this.initial,
    required this.languages,
    required this.onSubmit,
    this.submitting = false,
    this.failure,
    this.onEdited,
    super.key,
  });

  /// The household the form opens with. Read once.
  final Household initial;

  /// The server's language catalogue, which the language picker reads.
  final LanguageRemoteDataSource languages;

  /// Invoked with validated values. `description` is null when blank, and
  /// `memberInvitePolicy` is null when no option is chosen. `reach` and
  /// `gamePoolReach` are what their options hold, null for one left as it
  /// is and never [Reach.unknown]; `language` is the one picked or cached,
  /// null for none.
  final void Function({
    required String name,
    String? description,
    MemberInvitePolicy? memberInvitePolicy,
    Reach? reach,
    LanguageTagRef? language,
    Reach? gamePoolReach,
  })
  onSubmit;

  /// When true, the fields, the options and the language button are
  /// read-only: they keep their place in the focus order and ignore input.
  /// The submit button shows its progress label.
  final bool submitting;

  /// The failure of the last submit, shown directly above the submit button.
  final BgeFormFailure? failure;

  /// Invoked on every value change, so the caller can retire a failure that
  /// describes the values being replaced.
  final VoidCallback? onEdited;

  /// Stable finder keys for widget tests.
  static const Key nameFieldKey = Key('edit_household.name');
  static const Key descriptionFieldKey = Key('edit_household.description');
  static const Key submitButtonKey = Key('edit_household.submit');

  /// The option that leaves a policy this client does not know as it is.
  static const Key policyUnchangedKey = Key('edit_household.policy_unchanged');

  /// Per-option key: `edit_household.policy_<name>`.
  static Key policyOptionKey(MemberInvitePolicy policy) =>
      Key('edit_household.policy_${policy.name}');

  /// The button that opens the language picker.
  static const Key languageButtonKey = Key('edit_household.language');

  /// Per-rung key of who can see the household:
  /// `edit_household.reach_<name>`.
  static Key reachOptionKey(Reach reach) =>
      HouseholdReachOptions.optionKey(_reachKeyPrefix, reach);

  /// The option that leaves a reach this client could not read as it is.
  static final Key reachUnchangedKey = HouseholdReachOptions.unchangedKey(
    _reachKeyPrefix,
  );

  /// Per-rung key of who can open the game pool:
  /// `edit_household.game_pool_reach_<name>`.
  static Key gamePoolReachOptionKey(Reach reach) =>
      HouseholdReachOptions.optionKey(_gamePoolReachKeyPrefix, reach);

  /// The option that leaves a game pool reach this client could not read as
  /// it is.
  static final Key gamePoolReachUnchangedKey =
      HouseholdReachOptions.unchangedKey(_gamePoolReachKeyPrefix);

  static const String _reachKeyPrefix = 'edit_household.reach';
  static const String _gamePoolReachKeyPrefix =
      'edit_household.game_pool_reach';

  /// The policies offered, in the order the form lists them. Never
  /// [MemberInvitePolicy.unknown], which has no wire name.
  static const List<MemberInvitePolicy> _offered = [
    MemberInvitePolicy.direct,
    MemberInvitePolicy.needsApproval,
    MemberInvitePolicy.off,
  ];

  @override
  State<EditHouseholdForm> createState() => _EditHouseholdFormState();
}

class _EditHouseholdFormState extends State<EditHouseholdForm> {
  late final FormGroup _form;

  /// Whether the cache held a policy this client knows, so one is
  /// preselected.
  late final bool _policyKnown;

  /// Who can see the household, and who can open its game pool, as the
  /// cache held them: [Reach.unknown] for one this client has not read.
  late final Reach _storedReach;
  late final Reach _storedGamePoolReach;

  /// Whether the cache named a language for the household. Without its
  /// name beside it, the row says that one is set.
  late final bool _languageStored;

  /// What the game pool held before a narrower household moved it down,
  /// for as long as it is held down. Null otherwise.
  Reach? _gamePoolNarrowedFrom;

  /// Whether the language shown, and the line about a narrowed game pool,
  /// are news: changed since the form opened and since the picker last
  /// did. Each is a live region only while it is.
  bool _languageIsNews = false;
  bool _narrowingIsNews = false;

  StreamSubscription<Object?>? _editSubscription;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    final policy = initial.settings?.memberInvitePolicy;
    _policyKnown = policy != null && policy != MemberInvitePolicy.unknown;
    _storedReach = initial.reach;
    _storedGamePoolReach = initial.settings?.gamePoolReach ?? Reach.unknown;
    _languageStored = initial.languageTagId != null;
    _form = FormGroup({
      'name': FormControl<String>(
        value: initial.name,
        // The server accepts a blank name (backend#884), so this validator
        // is the only guard.
        validators: [Validators.required],
      ),
      'description': FormControl<String>(value: initial.description),
      // Null leaves a reach as it is, which is all there is to choose for
      // one this client could not read: unknown is never sent (#123).
      'reach': FormControl<Reach>(value: _known(_storedReach)),
      'language': FormControl<LanguageTagRef>(value: initial.language),
      'gamePoolReach': FormControl<Reach>(value: _known(_storedGamePoolReach)),
      'policy': FormControl<MemberInvitePolicy>(
        value: _policyKnown ? policy : null,
      ),
    });
    _editSubscription = _form.valueChanges.listen((_) {
      if (mounted) widget.onEdited?.call();
    });
  }

  /// [reach], or null for one this client could not read.
  static Reach? _known(Reach reach) => reach == Reach.unknown ? null : reach;

  Reach? get _reach => _form.control('reach').value as Reach?;

  Reach? get _gamePoolReach => _form.control('gamePoolReach').value as Reach?;

  LanguageTagRef? get _language =>
      _form.control('language').value as LanguageTagRef?;

  /// The widest the game pool may be chosen: the household's reach as the
  /// form holds it, or as the cache held it where the form leaves it alone.
  ///
  /// With neither known, the game pool's own reach as the cache held it.
  /// The server keeps it within the household's reach (backend#367), so it
  /// is within the reach this client could not read, and a user who moves
  /// off it can move back. With that unknown too, its members only.
  Reach get _gamePoolCap =>
      _reach ??
      _known(_storedReach) ??
      _known(_storedGamePoolReach) ??
      Reach.private;

  /// What the language row says where no language is picked or cached by
  /// name.
  String _noLanguageName(HouseholdLocalizations l10n) {
    // The cache names one, without its name.
    if (_languageStored) return l10n.editHouseholdLanguageNotKnown;
    // Cached before this client read reach and language (#123): its
    // language was never read, which is not the same as none. A reach this
    // build doesn't know, a newer server rung, lands here too: nothing on
    // the row tells them apart, and today's server sends only known rungs.
    if (_storedReach == Reach.unknown) return l10n.editHouseholdLanguageUnread;
    return l10n.editHouseholdLanguageNone;
  }

  /// Who can see the household changed. A game pool that reaches further
  /// moves down to it, and one this form moved down goes back up as far as
  /// [reach] lets it.
  ///
  /// Both controls change before the one frame that draws them, so the
  /// game pool's wider rung is never drawn both chosen and disabled.
  void _onReachChanged(Reach? reach) {
    // Where the game pool stood before this form moved it.
    final wanted = _gamePoolNarrowedFrom ?? _gamePoolReach;
    setState(() {
      if (reach != null && wanted != null && wanted.reachesFurtherThan(reach)) {
        // News where the line was not showing, or says a further move.
        _narrowingIsNews = true;
        _gamePoolNarrowedFrom = wanted;
        _form.control('gamePoolReach').value = reach;
      } else if (_gamePoolNarrowedFrom != null) {
        _gamePoolNarrowedFrom = null;
        _form.control('gamePoolReach').value = wanted;
      }
      _form.control('reach').value = reach;
    });
  }

  /// The user chose who can open the game pool. It is their choice now, so
  /// nothing of this form's doing is left to put back.
  void _onGamePoolReachChanged(Reach? reach) => setState(() {
    _gamePoolNarrowedFrom = null;
    _form.control('gamePoolReach').value = reach;
  });

  /// Opens the language picker, and takes the language picked. Dismissed,
  /// it changes nothing.
  Future<void> _chooseLanguage() async {
    // Whatever was said has been said: this page's semantics come back as
    // new nodes when the picker closes, and a live region among them would
    // be read out again.
    setState(() {
      _languageIsNews = false;
      _narrowingIsNews = false;
    });
    final picked = await showLanguageTagPicker(
      context,
      remote: widget.languages,
      title: HouseholdLocalizations.of(
        context,
      ).editHouseholdLanguagePickerTitle,
    );
    // The form can go while the picker is up, as when the viewer's role is
    // lost under it.
    if (picked == null || !mounted) return;
    setState(() {
      _languageIsNews = true;
      _form.control('language').value = picked;
    });
  }

  @override
  void dispose() {
    unawaited(_editSubscription?.cancel());
    _form.dispose();
    super.dispose();
  }

  void _submit() {
    // Saving is a direct write (#49). Returning before the validity check
    // keeps an offline press from marking the form touched, which would show
    // errors the user has not caused.
    if (widget.submitting || BgeConnectivityScope.offlineOf(context)) return;
    if (!_form.valid) {
      _form.rejectSubmit();
      return;
    }
    final name = (_form.control('name').value as String?)?.trim() ?? '';
    final description = (_form.control('description').value as String?)?.trim();
    widget.onSubmit(
      name: name,
      description: (description == null || description.isEmpty)
          ? null
          : description,
      memberInvitePolicy: _form.control('policy').value as MemberInvitePolicy?,
      reach: _reach,
      language: _language,
      gamePoolReach: _gamePoolReach,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);
    final note = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    // The look of `BgeFieldNote`, for the lines under the game pool options.
    final fieldNote = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    final language = _language;
    final gamePoolReach = _gamePoolReach;
    final gamePoolCap = _gamePoolCap;
    // The rung the game pool holds is never out of reach under it, even
    // where the cache held one wider than the household's reach, which the
    // server shouldn't. Only another, wider rung is.
    bool outOfReach(Reach rung) =>
        rung != gamePoolReach && rung.reachesFurtherThan(gamePoolCap);
    // The rung the game pool holds is always listed, or none would show as
    // chosen: it can be one the form doesn't offer that isn't the cached
    // one, when the household narrowed to a rung of its own.
    final gamePoolCurrent =
        gamePoolReach != null &&
            !householdReachesOffered.contains(gamePoolReach)
        ? gamePoolReach
        : _storedGamePoolReach;
    final gamePoolCapped = {
      ...householdReachesOffered,
      gamePoolCurrent,
    }.any(outOfReach);

    return ReactiveForm(
      formGroup: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          BgeTextField(
            key: EditHouseholdForm.nameFieldKey,
            formControlName: 'name',
            label: l10n.createHouseholdNameLabel,
            readOnly: widget.submitting,
            validationMessages: {
              ValidationMessage.required: (_) =>
                  l10n.createHouseholdNameRequired,
            },
          ),
          const BgeGap.md(),
          BgeTextField(
            key: EditHouseholdForm.descriptionFieldKey,
            formControlName: 'description',
            label: l10n.createHouseholdDescriptionLabel,
            readOnly: widget.submitting,
            textInputAction: TextInputAction.done,
            minLines: 1,
            maxLines: 3,
            onSubmitted: _submit,
          ),
          const BgeGap.lg(),
          Text(l10n.householdReachHeading, style: theme.textTheme.titleMedium),
          const BgeGap.sm(),
          HouseholdReachOptions(
            keyPrefix: EditHouseholdForm._reachKeyPrefix,
            value: _reach,
            offered: householdReachesOffered,
            current: _storedReach,
            offerUnchanged: _storedReach == Reach.unknown,
            copy: (rung) => householdReachCopy(l10n, rung),
            readOnly: widget.submitting,
            onChanged: _onReachChanged,
          ),
          const BgeGap.lg(),
          Text(
            l10n.editHouseholdLanguageLabel,
            style: theme.textTheme.titleMedium,
          ),
          const BgeGap.xs(),
          // A live region once picked: the pick is made in the picker, over
          // this page, and is said as the picker closes.
          Semantics(
            container: true,
            liveRegion: _languageIsNews,
            child: Text(
              language?.name ?? _noLanguageName(l10n),
              style: theme.textTheme.bodyLarge,
            ),
          ),
          const BgeGap.xs(),
          // Drawn once, and read with the button, as its hint: a note in a
          // node of its own is not read when the button takes focus.
          ExcludeSemantics(
            child: Text(l10n.editHouseholdLanguageNoRemove, style: note),
          ),
          const BgeGap.sm(),
          // The picker reads the server, so it waits for a connection, as
          // Save does (#49). It is the language's control: while a save is
          // on its way it is read-only like the fields, enabled so that it
          // keeps the focus, and ignoring a press (STYLE_GUIDE, "In-flight
          // forms").
          BgeOnlineOnly(
            child: Semantics(
              hint: l10n.editHouseholdLanguageNoRemove,
              child: BgeInertButton(
                inert: widget.submitting,
                label: l10n.editHouseholdLanguageChoose,
                onPressed: offline ? null : () => unawaited(_chooseLanguage()),
                builder: (context, focusNode, onPressed) => OutlinedButton(
                  key: EditHouseholdForm.languageButtonKey,
                  focusNode: focusNode,
                  onPressed: onPressed,
                  child: Text(l10n.editHouseholdLanguageChoose),
                ),
              ),
            ),
          ),
          const BgeGap.lg(),
          Text(l10n.gamePoolReachHeading, style: theme.textTheme.titleMedium),
          const BgeGap.sm(),
          HouseholdReachOptions(
            keyPrefix: EditHouseholdForm._gamePoolReachKeyPrefix,
            value: gamePoolReach,
            offered: householdReachesOffered,
            current: gamePoolCurrent,
            offerUnchanged: _storedGamePoolReach == Reach.unknown,
            isDisabled: outOfReach,
            disabledReason: l10n.editHouseholdGamePoolCapped,
            copy: (rung) => gamePoolReachCopy(l10n, rung),
            readOnly: widget.submitting,
            onChanged: _onGamePoolReachChanged,
          ),
          // Not `BgeFieldNote`, which is always a live region: the capped
          // line is never one, and the narrowed line stops being one under
          // the picker.
          if (gamePoolCapped) ...[
            const BgeGap.sm(),
            Text(l10n.editHouseholdGamePoolCapped, style: fieldNote),
          ],
          if (_gamePoolNarrowedFrom != null) ...[
            const BgeGap.sm(),
            // A live region: it answers a choice made on another control.
            Semantics(
              container: true,
              liveRegion: _narrowingIsNews,
              child: Text(l10n.editHouseholdGamePoolNarrowed, style: fieldNote),
            ),
          ],
          const BgeGap.lg(),
          Text(
            l10n.editHouseholdPolicyLabel,
            style: theme.textTheme.titleMedium,
          ),
          const BgeGap.xs(),
          Text(
            l10n.editHouseholdPolicyIntro,
            style: theme.textTheme.bodyMedium,
          ),
          if (!_policyKnown) ...[
            const BgeGap.sm(),
            Text(
              l10n.editHouseholdPolicyNotKnown,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const BgeGap.sm(),
          ReactiveValueListenableBuilder<MemberInvitePolicy>(
            formControlName: 'policy',
            // Nullable, so that leaving it as it is is an option like the
            // others.
            builder: (context, control, _) => RadioGroup<MemberInvitePolicy?>(
              groupValue: control.value,
              // Read-only while submitting, as the fields are: the options
              // stay in the focus order and simply ignore a change.
              onChanged: (policy) {
                if (!widget.submitting) control.value = policy;
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_policyKnown)
                    BgeRowFocusRing(
                      outsideSides: true,
                      builder: (context, row) =>
                          RadioListTile<MemberInvitePolicy?>(
                            key: EditHouseholdForm.policyUnchangedKey,
                            focusNode: row.focusNode,
                            onFocusChange: row.onFocusChange,
                            value: null,
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.editHouseholdPolicyUnchanged),
                            subtitle: Text(
                              l10n.editHouseholdPolicyUnchangedDetail,
                            ),
                          ),
                    ),
                  for (final policy in EditHouseholdForm._offered)
                    _option(l10n, policy),
                ],
              ),
            ),
          ),
          const BgeGap.lg(),
          BgeFormActions(
            failure: widget.failure,
            action: BgeOnlineOnly(
              enabled: !widget.submitting,
              child: BgeSubmitButton(
                key: EditHouseholdForm.submitButtonKey,
                label: l10n.editHouseholdSave,
                progressLabel: l10n.editHouseholdSaving,
                submitting: widget.submitting,
                onPressed: offline ? null : _submit,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Widget _option(
    HouseholdLocalizations l10n,
    MemberInvitePolicy policy,
  ) {
    final (title, detail) = _labels(l10n, policy);
    return BgeRowFocusRing(
      outsideSides: true,
      builder: (context, row) => RadioListTile<MemberInvitePolicy?>(
        key: EditHouseholdForm.policyOptionKey(policy),
        focusNode: row.focusNode,
        onFocusChange: row.onFocusChange,
        value: policy,
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(detail),
      ),
    );
  }

  /// An option's title, and the line under it saying what it means.
  static (String, String) _labels(
    HouseholdLocalizations l10n,
    MemberInvitePolicy policy,
  ) => switch (policy) {
    MemberInvitePolicy.direct => (
      l10n.editHouseholdPolicyDirect,
      l10n.editHouseholdPolicyDirectDetail,
    ),
    MemberInvitePolicy.needsApproval => (
      l10n.editHouseholdPolicyNeedsApproval,
      l10n.editHouseholdPolicyNeedsApprovalDetail,
    ),
    MemberInvitePolicy.off => (
      l10n.editHouseholdPolicyOff,
      l10n.editHouseholdPolicyOffDetail,
    ),
    // Never offered; see EditHouseholdForm._offered.
    MemberInvitePolicy.unknown => ('', ''),
  };
}
